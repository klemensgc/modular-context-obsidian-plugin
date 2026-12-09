// Wiersz „mojego” agenta (R2, decyzje D1–D9) jako źródło linii kierunku A (WP-MINIMAL-A §4.3):
// z wiersza demona (`WidgetModel.rows`, `mine`) liczy stan (kolor kropki), zdanie, róg i treść do rozłożenia (pytanie
// z opcjami albo zgoda). Linie, „More · N” i rozłożenie buduje `WidgetLines` (MOCore); tu jeszcze pilność dla kliku
// w pas (D3: terminal najpilniejszego), stan interakcji trzymany przez kontroler (`WidgetInteraction`) i lewe skrzydło
// R2 (D5). Etykiety po angielsku.
import CoreGraphics
import Foundation

/// Pilność agenta dla kliku w pas i lewego skrzydła (D3, D5): czeka (0) > skończył (1) > pracuje (2) > reszta (3).
/// Skończył krótką turę (`shortTurn`) liczy się jak reszta: zielona kropka zostaje, pierwszeństwa przed pracującym nie ma.
/// Kolejność linii kierunku A liczy `WidgetLineUrgency` (sześć rang, §3.2).
public enum WidgetUrgency {
  public static func rank(_ a: WidgetAgent) -> Int {
    switch a.group {
    case "needs": return 0
    case "done": return a.shortTurn ? 3 : 1
    case "working": return 2
    default: return 3
    }
  }

  /// Najpilniejszy z listy identyfikatorów (remis = kolejność listy); nil = pusta lista albo brak wierszy.
  public static func top(_ ids: [String], rows: [String: WidgetAgent]) -> String? {
    ids.enumerated().compactMap { i, id in rows[id].map { (i, id, rank($0)) } }
      .min { $0.2 != $1.2 ? $0.2 < $1.2 : $0.0 < $1.0 }?.1
  }
}

/// Stan wiersza (kolor kropki, rodzaj karty).
public enum WidgetRowState: String, Equatable, Sendable {
  case question, permission, waiting, failed, done, working, idle

  public var hue: WidgetHue {
    switch self {
    case .question, .permission, .waiting: return .amber
    case .failed: return .red
    case .done: return .green
    case .working: return .cu
    case .idle: return .dim
    }
  }

  /// Czeka na człowieka (świeci do odpowiedzi, D5).
  public var waits: Bool { self == .question || self == .permission || self == .waiting || self == .failed }
}

/// Treść karty rozłożonego wiersza.
public enum WidgetCard: Equatable, Sendable {
  /// Pytanie z opcjami (pusta lista opcji = tylko głos albo terminal).
  case question(WidgetAgentQuestion)
  /// Prośba o pozwolenie z pełnym poleceniem (D9).
  case permission(WidgetPermission)
  /// Czeka bez danych do odpowiedzi w widgecie (np. plan — zawsze w terminalu, D9).
  case waiting(String)
  case failed(String)
  /// Pracuje: linia statusu, postęp 0…1 (nil = bez miary) i liczba („3/5”, fazy „2/4”).
  case working(line: String, progress: Double?, label: String?)
  case done(String)
  case idle(String)
}

/// Wysyłka odpowiedzi z karty (wzorzec: wybrany wiersz ✓, reszta przygasa; nieaktualna akcja = jedna szara linia).
public enum WidgetSendState: Equatable, Sendable {
  /// W drodze; `option` = indeks wybranej opcji (nil = tekst, pozwolenie).
  case sending(option: Int?)
  case sent(option: Int?)
  /// Demon odmówił albo nie odpowiedział: jedno zdanie w miejscu paska wysyłki.
  case failed(String)
}

/// Wiersz listy.
public struct WidgetListRow: Equatable, Sendable, Identifiable {
  public var id: String
  public var name: String
  public var state: WidgetRowState
  /// Krótka linia obok nazwy (jedna linia).
  public var status: String
  /// Prawy róg: czas czekania / tury („12m”), liczba zadań („3/5”); nil = pusty.
  public var corner: String?
  public var pinned: Bool
  public var bell: Bool
  public var card: WidgetCard
  public var send: WidgetSendState?
  /// Wiersz z szuflady „Others”.
  public var other: Bool
  /// R3 S6: „Stop turn” w karcie pracującego (demon może przerwać turę: `canInterrupt`).
  public var canStop: Bool = false
  /// Sprzątanie (16.11): stare pytanie w „Recent” (`mine.stale`) — wiersz wyszarzony.
  public var stale: Bool = false
  /// Sprzątanie: „×” po najechaniu (demon z `mine.rules`, wiersz nieprzypięty i niepracujący).
  public var canDismiss: Bool = false
  /// FOLLOW (§2.2): demon ma `follow` — pinezka = Follow, bez dzwonka. `pinned` znaczy wtedy „śledzony wprost”.
  public var follow: Bool = false
  /// FOLLOW: śledzony przez grupę (nazwa grupy; pinezka przygaszona, „Following via …”); nil = nie.
  public var via: String?
  /// Skończył krótką turę (`shortTurn` demona): zielony, ale bez pierwszeństwa przed pracującym.
  public var shortTurn: Bool = false

  public init(id: String, name: String, state: WidgetRowState, status: String, corner: String? = nil,
              pinned: Bool = false, bell: Bool = false, card: WidgetCard, send: WidgetSendState? = nil,
              other: Bool = false) {
    self.id = id
    self.name = name
    self.state = state
    self.status = status
    self.corner = corner
    self.pinned = pinned
    self.bell = bell
    self.card = card
    self.send = send
    self.other = other
  }

  public var hue: WidgetHue { state.hue }
  public var displayName: String { name.isEmpty ? "Agent" : name }
}

/// Stan interakcji treści (trzyma kontroler; czysta wartość).
public struct WidgetInteraction: Equatable, Sendable {
  /// Linia pod kursorem (pinezka Follow, D5).
  public var hoverRow: String?
  /// Tryb treści kierunku A: linie, „More”, rozłożona linia, linia samoczynna (§3.1).
  public var mode: WidgetLinesBody.Mode = .lines
  /// Linie, które mają raz mignąć w swoim miejscu (alarm agenta przy rozwiniętej skorupie, §3.4).
  public var blink: Set<String> = []
  /// Zamrożona kolejność i skład linii przy rozwiniętej skorupie: kontroler zapisuje narysowane linie,
  /// kasuje przy zwinięciu, zmianie filtra i „Clear finished”.
  public var freeze = WidgetLineFreeze()
  /// Kropka tabu pod kursorem (D4: sama nazwa tabu pod kropką).
  public var tabHover: String?
  /// Element strony śledzonych pod kursorem w spoczynku: etykieta „co się dzieje” pod pasem.
  public var wingHover: WidgetWingHover?
  public var sends: [String: WidgetSendState] = [:]
  /// Przypięcie/dzwonek ustawione kliknięciem, zanim demon je potwierdzi (D6: wiersz od razu wjeżdża na górę).
  public var pinOverrides: [String: WidgetPin] = [:]
  /// „Skończył” obejrzany (klik w lewe skrzydło): klucz `id@lastActive` (D5: gaśnie po wejściu).
  public var enteredDone: Set<String> = []
  /// R3 S1: kropka taba w trakcie przeciągania (po prawej zostaje w jej miejscu luka).
  public var draggingTab: String?
  /// Sprzątanie (16.11): wiersze schowane gestem („×”, „Clear finished”), zanim migawka demona je potwierdzi.
  public var dismissed: Set<String> = []
  /// Szuflada „Others” rozwinięta w miejscu, pod listą (klik w wiersz „Others”; zwinięcie skorupy ją zamyka).
  public var othersOpen = false

  public init(hoverRow: String? = nil, mode: WidgetLinesBody.Mode = .lines, tabHover: String? = nil) {
    self.hoverRow = hoverRow
    self.mode = mode
    self.tabHover = tabHover
  }

  public static func doneKey(_ a: WidgetAgent) -> String { "\(a.id)@\(Int64(a.lastActive ?? 0))" }
}

/// Etykieta nazwy grupy pod kropką w spoczynku (D4) i ścieżka sprzed R2 — jedyne, co zostało z układu listy R2.
public enum WidgetListLayout {
  /// Etykieta tabu pod kropką (D4): wysokość i odstęp od pasa.
  public static let tabLabel: CGFloat = 22
  public static let tabLabelGap: CGFloat = 4
}

/// Czas krótko: „<1m”, „12m”, „1h 05”.
public enum WidgetShortClock {
  public static func text(ms: Double) -> String {
    let m = Int(max(0, ms) / 60_000)
    if m < 1 { return "<1m" }
    if m < 60 { return "\(m)m" }
    let rest = m % 60
    return "\(m / 60)h " + (rest < 10 ? "0\(rest)" : "\(rest)")
  }
}

public extension WidgetModel {
  /// Tryb rundy 2: demon podaje `mine`.
  var isMine: Bool { mine != nil }

  /// Najpilniejszy widoczny agent (D1, D3: klik w pas).
  var urgentId: String? {
    guard let mn = mine else { return focus?.agentId ?? waiting?.agentId }
    return WidgetUrgency.top(mn.visible, rows: rows)
  }

  /// Przypięci (D5) w kolejności z demona.
  var pinnedIds: [String] {
    guard let mn = mine else { return [] }
    return mn.visible.filter { mn.pin($0).pinned && rows[$0] != nil }
  }

  /// Cel kliknięcia w lewe skrzydło (D5): najstarszy czekający przypięty, a bez czekających agent z motywu.
  var leftWingTarget: String? {
    guard isMine else { return focus?.agentId }
    let waiting = pinnedIds.compactMap { rows[$0] }.filter { $0.group == "needs" }
    if let w = waiting.min(by: { ($0.lastActive ?? .infinity) < ($1.lastActive ?? .infinity) }) { return w.id }
    return focus?.agentId
  }

  /// Model z nadpisanymi przypięciami (kliknięcie przed potwierdzeniem demona).
  func applying(pins over: [String: WidgetPin], snapshot s: AgentsSnapshot) -> WidgetModel {
    guard var mn = s.mine, !over.isEmpty else { return self }
    for (id, p) in over { mn.pins[id] = p }
    var s2 = s
    s2.mine = mn
    return WidgetModel(snapshot: s2)
  }
}

/// Budowa listy z modelu.
public enum WidgetList {
  /// Stan wiersza z wiersza demona.
  public static func state(_ a: WidgetAgent) -> WidgetRowState {
    switch a.group {
    case "needs":
      if a.permission != nil { return .permission }
      if a.question != nil { return .question }
      return WidgetModel.isFailure(a) ? .failed : .waiting
    case "done": return .done
    case "working": return .working
    default: return .idle
    }
  }

  static func trimmed(_ s: String?) -> String {
    (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Linia agenta wciąż ma się czym rozłożyć: ta sama karta, z której `WidgetLines` bierze
  /// akcję `.open` — pytanie z opcjami, zgoda ALBO pytanie sędziego bez opcji (`report.question` przy stanie
  /// `waiting`). Wcześniej kontroler sprawdzał tylko `question`/`permission` i przy każdej migawce demona (1 s przy
  /// rozwiniętej skorupie) zamykał rozłożoną linię pytania sędziego pod nieruchomym kursorem.
  public static func opensLine(_ a: WidgetAgent?) -> Bool {
    guard let a else { return false }
    switch row(a, pin: WidgetPin(), now: nil, send: nil, other: false).card {
    case .question, .permission: return true
    default: return false
    }
  }

  /// Wiersz listy.
  public static func row(_ a: WidgetAgent, pin: WidgetPin, now: Double?, send: WidgetSendState?,
                         other: Bool) -> WidgetListRow {
    let st = state(a)
    let waitMs: Double? = (now != nil && a.lastActive != nil) ? max(0, now! - a.lastActive!) : nil
    // Etykieta wiersza: terminal wtyczki ma własną nazwę; sesja spoza niego (Terminal, aplikacja) — projekt albo folder.
    let label = a.inPlugin == true ? nil : a.placeLabel
    var status = ""
    var corner: String?
    let card: WidgetCard
    switch st {
    case .question:
      let q = a.question!
      status = q.text
      card = .question(q)
      corner = waitMs.map(WidgetShortClock.text)
    case .permission:
      var p = a.permission!
      // Zgoda Codexa: Allow tylko dla polecenia pokazanego w całości.
      if a.provider == "codex", p.truncated { p.answerInCodex = true }
      if a.provider == "codex", a.client == "codex-app" { p.inCodexApp = true }
      status = p.tool.isEmpty ? "Wants permission" : "Wants to run \(p.tool)"
      card = .permission(p)
      corner = waitMs.map(WidgetShortClock.text)
    case .waiting:
      let t = WidgetModel.waitingText(a)
      status = t.isEmpty ? "Waiting for you" : t
      // Pytanie sędziego bez danych opcji (stary demon): karta pytania z samym głosem.
      if let q = a.report?.question, !trimmed(q).isEmpty {
        card = .question(WidgetAgentQuestion(text: trimmed(q)))
      } else {
        card = .waiting(t.isEmpty ? "Waiting for you. Open the terminal to answer." : t)
      }
      corner = waitMs.map(WidgetShortClock.text)
    case .failed:
      let t = WidgetModel.waitingText(a)
      status = t.isEmpty ? "Hit an error" : t
      card = .failed(t.isEmpty ? "Stopped on an error." : t)
      corner = waitMs.map(WidgetShortClock.text)
    case .working:
      let line = WidgetModel.statusLine(a)
      status = line.isEmpty ? "Working" : line
      var label: String?
      var frac: Double?
      // Jak tarcza (`focusWorkflow`): zakończony przebieg sprzed nowej tury nie udaje jej postępu.
      if let wf = WidgetModel.focusWorkflow(a, now: now) {
        frac = wf.fraction
        if let c = wf.currentPhase { label = "\(c)/\(wf.phases.count)" }
      } else if let t = a.tasks, t.total > 0 {
        frac = t.fraction
        label = "\(t.done)/\(t.total)"
      }
      corner = label ?? a.elapsedMs.map(WidgetShortClock.text)
      card = .working(line: status, progress: frac, label: label)
    case .done:
      let line = WidgetModel.statusLine(a)
      status = line.isEmpty ? "Finished" : line
      card = .done(line.isEmpty ? "Finished." : line)
    case .idle:
      // Sesja spoza terminali wtyczki ma w nazwie tylko tytuł nadany przez agenta: nazwą wiersza jest wtedy miejsce
      // pracy, a tytuł zostaje zdaniem spoczywającego wiersza.
      let title = trimmed(a.name)
      status = label != nil && !title.isEmpty && title != label ? title : "Idle"
      card = .idle("Idle")
      corner = waitMs.map(WidgetShortClock.text)
    }
    var r = WidgetListRow(id: a.id, name: label ?? a.name, state: st, status: status, corner: corner, pinned: pin.pinned,
                          bell: pin.bell, card: card, send: send, other: other)
    r.canStop = st == .working && a.canInterrupt == true
    r.shortTurn = st == .done && a.shortTurn
    return r
  }

  /// Limit nazwy wiersza z etykietą i tytułem (`distinctNames`): więcej niż `WidgetLineText.nameMax`, żeby tytuł był
  /// czytelny. Wiersz czekający na człowieka (pytanie, zgoda, błąd) dostaje nazwę w dawnym limicie
  /// (`distinctNames(_:limit: WidgetLineText.nameMax)`): jego zdanie nigdy nie oddaje miejsca nazwie.
  public static let labeledNameMax = 24

  /// Nazwy wierszy, gdy kilka sesji spoza terminali wtyczki ma tę samą etykietę miejsca (np. dwie sesje z Terminala
  /// w tym samym folderze): etykieta i skrócony tytuł sesji nadany przez agenta („a · Pick a test…”), razem najwyżej
  /// `limit` znaków (domyślnie `labeledNameMax`). Bez kolizji, bez tytułu albo przy tytule równym etykiecie wiersz nie ma wpisu
  /// (zostaje sama etykieta). Sesje o identycznym pełnym tytule dostają na końcu numer kolejny (po identyfikatorze wiersza,
  /// więc stały między odczytami): „a · Fix the… 1”, „a · Fix the… 2”.
  public static func distinctNames(_ agents: [WidgetAgent], limit: Int = labeledNameMax) -> [String: String] {
    var byLabel: [String: [WidgetAgent]] = [:]
    for a in agents where a.inPlugin != true {
      guard let l = a.placeLabel else { continue }
      byLabel[l, default: []].append(a)
    }
    var out: [String: String] = [:]
    for (label, group) in byLabel where group.count > 1 {
      var named: [String: String] = [:]
      for a in group {
        let title = WidgetLineText.flatten(a.name)
        guard !title.isEmpty, title != label else { continue }
        named[a.id] = labeled(label, title, words: true, limit: limit)
      }
      // Tytuły o wspólnym początku: po granicy słowa dalej równe — wtedy cięcie po znakach (więcej liter zostaje).
      let counts = Dictionary(named.values.map { ($0, 1) }, uniquingKeysWith: +)
      var cut: [String: String] = [:]
      for (id, n) in named {
        guard counts[n, default: 0] > 1, let a = group.first(where: { $0.id == id }) else { cut[id] = n; continue }
        cut[id] = labeled(label, WidgetLineText.flatten(a.name), words: false, limit: limit)
      }
      // Dalej równe (identyczne pełne tytuły albo długi wspólny początek): numer kolejny w tej samej granicy długości.
      var same: [String: [String]] = [:]
      for (id, n) in cut { same[n, default: []].append(id) }
      for (n, ids) in same {
        guard ids.count > 1 else { out[ids[0]] = n; continue }
        for (i, id) in ids.sorted().enumerated() {
          let a = group.first { $0.id == id }!
          let mark = " \(i + 1)"
          out[id] = labeled(label, WidgetLineText.flatten(a.name), words: false, reserve: mark.count, limit: limit) + mark
        }
      }
    }
    return out
  }

  /// „etykieta · tytuł” w granicy nazwy linii: przy `labeledNameMax` etykieta najwyżej do jednej trzeciej (tytuł odróżnia
  /// wiersze, więc dostaje resztę), przy krótszym limicie (`WidgetLineText.nameMax`) do połowy, jak dawniej; tytuł ucięty
  /// z wielokropkiem na granicy słowa (`words`) albo po znakach; `reserve` znaków zostaje wolnych na końcu (numer kolejny).
  static func labeled(_ label: String, _ title: String, words: Bool, reserve: Int = 0, limit: Int = labeledNameMax) -> String {
    let max = limit - reserve, sep = " · "
    let share = limit > WidgetLineText.nameMax ? max / 3 : max / 2
    let lab = label.count <= share ? label : WidgetLineText.clip(label, max: share)
    let room = Swift.max(2, max - lab.count - sep.count)
    guard title.count > room else { return lab + sep + title }
    if words { return lab + sep + WidgetLineText.clipWords(title, max: room) }
    var head = String(title.prefix(room - 1))
    while let c = head.last, c == " " || ",;:–—-(".contains(c) { head.removeLast() }
    return lab + sep + head + "…"
  }

  /// Lewe skrzydło (D5): motyw najpilniejszego przypiętego (bez kluczy alarmów — klik prowadzi do terminala) i małe
  /// kropki pozostałych przypiętych (najwyżej `maxPinnedDots`). Bez kropek alarmów.
  public static let maxPinnedDots = 4

  public static func leftWing(model m: WidgetModel, queue: [WidgetAlarmItem], flow: AlarmFlow, link: AgentsLink,
                              pulse: WidgetWingPulse, interaction i: WidgetInteraction) -> [WidgetBandItem] {
    guard var motif = WidgetViewState.wingMotif(model: m, queue: queue, flow: flow, link: link, pulse: pulse) else {
      return []
    }
    switch motif {
    case let .finished(_, sending):
      if let f = m.focus, let a = m.rows[f.agentId], i.enteredDone.contains(WidgetInteraction.doneKey(a)) {
        motif = .resting
      } else {
        motif = .finished(alarmKey: nil, sending: sending)
      }
    case let .waiting(hue, _, sending):
      motif = .waiting(hue: hue, alarmKey: nil, sending: sending)
    default:
      break
    }
    var out: [WidgetBandItem] = [.motif(motif)]
    let rest = m.pinnedIds.filter { $0 != m.focus?.agentId }.compactMap { m.rows[$0] }
    out += rest.prefix(maxPinnedDots).map { .mini(state($0).hue) }
    return out
  }
}
