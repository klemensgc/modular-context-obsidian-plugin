// Lewe skrzydło widgetu (ANIM):
// zamiast kręcącego się mini pierścienia jeden motyw obserwowanego. Czysta logika (bez SwiftUI, bez zegara): który
// motyw, jaka liczba, jaki ułamek i czy właśnie była akcja (iskra). Widok (`WingMotifView` w celu aplikacji) tylko rysuje.
//
// Motywy (dec. 1–5):
// - pracuje → `progress`: cienka linia wypełnia się z postępem (zadania `tasks` done/total), obok po lewej mała
//   liczba mono „3/5”; przy każdej akcji agenta (zmiana `lastActive`, `detail`, postępu) na czole linii zapala się
//   iskra (`WidgetWingPulse.seq` rośnie). Bez listy zadań: pusta linia z samą iskrą, bez liczby;
// - workflow (obserwowany prowadzi fazy i pod-agentów) → ta sama linia; liczba = fazy („2/4”), linia = domknięte
//   fazy plus udział bieżącej (WIDGET-FAZY 14.11, wzór tarczy modułu), więc start następnej fazy jej nie cofa, a
//   `WidgetWingPulse` trzyma ją w obrębie przebiegu (faza, która dobiera pod-agentów, też nie cofa). Biegnący workflow
//   trzyma linię, nawet gdy własna tura sesji jest `done`/`idle` (jak tarcza; pytanie agenta ma pierwszeństwo).
//   Koniec przebiegu (demon FOCUS-WF, `outcome`): ukończony → ptaszek, porażka (`failed`/`killed`) → czerwona
//   kropka, oba z alarmem „done” obserwowanego. Wariant wybiera JEDNO miejsce: `WingWorkflowStyle.selected` (dziś
//   tylko A, `.minimal`; warianty B–E z makiety czekają na decyzję właściciela);
// - skończył → `finished`: w widoku ptaszek się rysuje z krótkim zielonym błyskiem, potem spokojna zielona kropka;
//   kropka niesie alarm obserwowanego (klik = ack), więc ten alarm nie ma już osobnej kropki obok;
// - czeka na Ciebie → `waiting`: bursztynowa kropka z wolnym oddechem poświaty (porażka: czerwona), też z alarmem;
// - obserwowany bezczynny → `resting`: przygaszona kropka bez ruchu;
// - nikogo nie obserwujesz → `sleeping`: śpiąca mini Glauka (chyba że `settings.glauka == false`: wtedy nic).
// Etykiet słownych („Done”, „needs you”) w pasie nie ma: jedyny tekst to liczba mono.
import CoreGraphics
import Foundation

/// Jedno miejsce wyboru wariantu skrzydła przy workflowie (makieta „Workflow: ta sama rodzina co linia agenta”).
/// Dziś jest tylko wariant A (rekomendacja); B „Świetliki”, C „Splot”, D „Pociąg faz”, E „Fala” dochodzą jako nowe
/// przypadki z własnym `progress(...)` i rysunkiem w `WingMotifView`, jeśli właściciel je wybierze.
public enum WingWorkflowStyle: String, Equatable, Sendable, CaseIterable {
  /// A: zwykła linia, liczba = fazy, linia = domknięte fazy plus udział bieżącej (`WidgetWorkflow.fraction`).
  case minimal

  /// Wybrany wariant.
  public static let selected: WingWorkflowStyle = .minimal

  /// Liczba i ułamek linii dla biegnącego workflowu. Bez faz z tytułem liczba spada na listę zadań (jeśli jest).
  public func progress(_ wf: WidgetWorkflow, tasks: WidgetRing) -> (label: String?, fraction: Double) {
    switch self {
    case .minimal:
      if let cur = wf.currentPhase { return ("\(cur)/\(wf.phases.count)", wf.fraction) }
      if case let .measured(done, total) = tasks, total > 0 { return ("\(done)/\(total)", wf.fraction) }
      return (nil, wf.fraction)
    }
  }
}

/// Linia postępu obserwowanego (pracuje).
public struct WingProgress: Equatable, Sendable {
  public enum Source: String, Equatable, Sendable { case tasks, workflow, none }

  /// „3/5” (zadania) albo „2/4” (fazy); nil = bez liczby.
  public var label: String?
  /// Wypełnienie 0…1; nil = pusta linia (bez listy zadań).
  public var fraction: Double?
  public var source: Source
  /// Licznik akcji (`WidgetWingPulse.seq`): każda zmiana zapala iskrę na czole linii.
  public var sparkSeq: Int

  public init(label: String?, fraction: Double?, source: Source, sparkSeq: Int = 0) {
    self.label = label
    self.fraction = fraction
    self.source = source
    self.sparkSeq = sparkSeq
  }
}

/// Motyw lewego skrzydła w spoczynku.
public enum WingMotif: Equatable, Sendable {
  case progress(WingProgress)
  /// Skończył: ptaszek → zielona kropka; `alarmKey` = alarm do potwierdzenia kliknięciem (nil = już potwierdzony).
  case finished(alarmKey: String?, sending: Bool)
  /// Czeka na Ciebie: oddychająca kropka (bursztyn; czerwień przy porażce).
  case waiting(hue: WidgetHue, alarmKey: String?, sending: Bool)
  /// Obserwowany bezczynny: przygaszona kropka bez ruchu.
  case resting
  /// Nikogo nie obserwujesz: śpiąca mini Glauka.
  case sleeping

  /// Klucz alarmu niesionego przez motyw (klik = ack).
  public var alarmKey: String? {
    switch self {
    case let .finished(k, _), let .waiting(_, k, _): return k
    default: return nil
    }
  }

  /// Szerokość w pasie (pt): liczba + odstęp + linia, ptaszek, kropka albo Glauka.
  public var width: CGFloat {
    switch self {
    case let .progress(p):
      guard let l = p.label else { return WingLayout.lineWidth }
      return WingLayout.labelWidth(l) + WingLayout.labelGap + WingLayout.lineWidth
    case .finished: return WingLayout.check
    case .waiting, .resting: return WidgetLayout.dot
    case .sleeping: return WingLayout.glauka
    }
  }
}

/// Wymiary motywów (pt). Jedno miejsce: widok rysuje z tych liczb, a szerokość skrzydła liczy się tu.
public enum WingLayout {
  /// Liczba mono w pasie: 11 pt (makieta 11 px; wyjątek od „nic poniżej 13” — pas ma zostać minimalny).
  public static let labelSize: CGFloat = 11
  /// Szerokość znaku kroju mono (JetBrains Mono i SF Mono: 0,6 em).
  public static let monoAdvance: CGFloat = 0.6
  public static let labelGap: CGFloat = 6
  public static let lineWidth: CGFloat = 28
  public static let lineThickness: CGFloat = 2
  /// Średnica iskry (rdzeń) i promień poświaty.
  public static let spark: CGFloat = 5
  public static let sparkGlow: CGFloat = 6
  /// Ptaszek skończonego (makieta 18 px przy pasie 48 px).
  public static let check: CGFloat = 14
  /// Schowana Glauka w pasie: pełna twarz w komórce znaku Maca (27 × 22 pt; przy pasie 32 pt na 14″ też się mieści).
  public static let glauka: CGFloat = SurfaceTokens.macCell.width

  /// Szerokość liczby (cyfry tabelaryczne, kroj mono), zaokrąglona w górę.
  public static func labelWidth(_ s: String) -> CGFloat { (CGFloat(s.count) * monoAdvance * labelSize).rounded(.up) }

  // Tempo SPOKOJNE: ruch ledwo widoczny.
  /// Iskra: rozbłysk i zanik (makieta `spark` 1,7 s, tu wolniej).
  public static let sparkSeconds: Double = 1.8
  /// Dobieg wypełnienia linii do nowego ułamka.
  public static let fillSeconds: Double = 0.9
  /// Rysowanie ptaszka, błysk, przejście w kropkę.
  public static let checkDrawSeconds: Double = 0.8
  public static let checkFlashSeconds: Double = 0.7
  public static let checkHoldSeconds: Double = 1.6
  public static let checkToDotSeconds: Double = 0.5
  /// Oddech bursztynowej kropki i tabu, który czeka (dec. 4 i 7: ok. 2,5 s, nie miga).
  public static let breathSeconds: Double = 2.5
  /// Oddech śpiącej Glauki.
  public static let sleepSeconds: Double = 4.8
}

/// Licznik akcji obserwowanego (iskra): porównuje ślad aktywności kolejnych migawek. Akcja = ten sam obserwowany,
/// dalej pracuje, a zmienił się `lastActive`, `detail` albo postęp. Zmiana obserwowanego i pierwsza migawka nie
/// zapalają iskry (nie było z czym porównać).
public struct WidgetWingPulse: Equatable, Sendable {
  public private(set) var agentId: String?
  public private(set) var activity: WidgetActivity?
  /// Ile iskier od startu (widok zapala iskrę przy każdej zmianie).
  public private(set) var seq = 0
  /// Ostatnia migawka zapaliła iskrę.
  public private(set) var sparked = false
  /// Zatrzask linii workflowu (WIDGET-FAZY): przebieg (agent + `id`) i największy ułamek, jaki pokazał. Linia nie cofa
  /// się w obrębie przebiegu, nawet gdy faza dobiera pod-agentów (1/1 → 1/2); nowy przebieg albo agent zaczyna od zera.
  public private(set) var workflowKey: String?
  public private(set) var workflowPeak: Double = 0

  public init() {}

  /// Klucz przebiegu do zatrzasku (tylko biegnący).
  static func runKey(_ f: WidgetFocus) -> String? {
    guard let w = f.workflow, w.isRunning else { return nil }
    return "\(f.agentId)#\(w.id ?? "")"
  }

  /// Ułamek linii po zatrzasku: nie mniej niż największy pokazany w tym samym przebiegu.
  public func workflowFraction(_ f: WidgetFocus, _ fraction: Double) -> Double {
    guard let k = WidgetWingPulse.runKey(f), k == workflowKey else { return fraction }
    return max(fraction, workflowPeak)
  }

  @discardableResult
  public mutating func observe(_ m: WidgetModel) -> Bool {
    guard let f = m.focus else {
      agentId = nil
      activity = nil
      sparked = false
      workflowKey = nil
      workflowPeak = 0
      return false
    }
    if let k = WidgetWingPulse.runKey(f), let w = f.workflow {
      workflowPeak = k == workflowKey ? max(workflowPeak, w.fraction) : w.fraction
      workflowKey = k
    } else {
      workflowKey = nil
      workflowPeak = 0
    }
    let spark = f.group == "working" && f.agentId == agentId && activity != nil && activity != f.activity
    agentId = f.agentId
    activity = f.activity
    sparked = spark
    if spark { seq += 1 }
    return spark
  }
}

public extension WidgetViewState {
  /// Motyw lewego skrzydła w spoczynku; nil = brak (demon nie działa albo Glauka wyłączona bez obserwowanego).
  static func wingMotif(model m: WidgetModel, queue: [WidgetAlarmItem], flow: AlarmFlow, link: AgentsLink,
                        pulse: WidgetWingPulse = WidgetWingPulse(),
                        style: WingWorkflowStyle = .selected) -> WingMotif? {
    guard case .up = link else { return nil }
    guard let f = m.focus else { return m.glauka == false ? nil : .sleeping }
    func alarm(_ kind: String) -> WidgetAlarmItem? { queue.last { $0.agentId == f.agentId && $0.kind == kind } }
    // Workflow (WIDGET-FAZY, jak tarcza modułu): biegnący trzyma linię, jego koniec zostaje na skrzydle; pytanie
    // agenta (`needs`) ma pierwszeństwo.
    if f.group != "needs", let wf = f.workflow {
      if wf.isRunning { return .progress(wingProgress(f, seq: pulse.seq, style: style, pulse: pulse)) }
      let a = alarm("done")
      let sending = a.map { flow.isSending($0.key) } ?? false
      return wf.failed ? .waiting(hue: .red, alarmKey: a?.key, sending: sending) : .finished(alarmKey: a?.key, sending: sending)
    }
    switch f.group {
    case "working":
      return .progress(wingProgress(f, seq: pulse.seq, style: style, pulse: pulse))
    case "needs":
      let a = alarm("needs")
      return .waiting(hue: f.failed ? .red : .amber, alarmKey: a?.key, sending: a.map { flow.isSending($0.key) } ?? false)
    case "done":
      let a = alarm("done")
      return .finished(alarmKey: a?.key, sending: a.map { flow.isSending($0.key) } ?? false)
    default:
      return .resting
    }
  }

  /// Linia pracującego: workflow (wariant z `style`) > lista zadań > pusta linia z iskrą.
  static func wingProgress(_ f: WidgetFocus, seq: Int, style: WingWorkflowStyle = .selected,
                           pulse: WidgetWingPulse = WidgetWingPulse()) -> WingProgress {
    if let wf = f.workflow, wf.isRunning {
      let p = style.progress(wf, tasks: f.ring)
      return WingProgress(label: p.label, fraction: pulse.workflowFraction(f, p.fraction), source: .workflow, sparkSeq: seq)
    }
    if case let .measured(done, total) = f.ring, total > 0 {
      return WingProgress(label: "\(done)/\(total)", fraction: f.ring.fraction, source: .tasks, sparkSeq: seq)
    }
    return WingProgress(label: nil, fraction: nil, source: .none, sparkSeq: seq)
  }
}

// MARK: - prawe skrzydło: znaki Twoich Maków

// Każdy Twój Mac ma w prawym skrzydle znak maszyny (komórka 27 × 22 pt); Mac, który ma stan, niesie przy znaku własny
// znak stanu: pomarańczową kropkę (prompt w drodze albo agent nad nim pracuje), bursztynowy krążek `?` (agent czeka
// tam na zgodę), zieloną (odpowiedź, nieotwarta) albo czerwoną (odmowa, wygaśnięcie, nieotwarte). Przy jednym Macu
// najwyżej jeden znak stanu, wybrany jedną czystą funkcją (`MacBandMark.pick`). Mac bez kontaktu przygasa i traci
// kropkę pracy oraz `?`; zielona i czerwona zostają (zapisane po tej stronie). Znak stanu nie zmienia szerokości
// skrzydła. Komórek, które nie mieszczą się w budżecie szerokości, nie ma: zostaje `+N` (`MacWing.layout`).

/// Stopień znaku stanu: wyższy wygrywa.
public enum MacMarkRank: Int, Comparable, Sendable, CaseIterable {
  case working = 1, answer, refused, ask

  public static func < (a: MacMarkRank, b: MacMarkRank) -> Bool { a.rawValue < b.rawValue }

  /// Barwa kropki (krążek `?` ma swoją).
  public var hue: WidgetHue {
    switch self {
    case .working: return .cu
    case .answer: return .green
    case .refused: return .red
    case .ask: return .amber
    }
  }
}

/// Twój prompt do jednego Maca, tak jak go widać po tej stronie.
public struct MacPrompt: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case working, answer, refused }
  public var taskId: String?
  /// Linia w rozmowie po lewej (nil = prompt wysłany inną drogą).
  public var line: Int?
  /// Sesja adresata, gdy ją znamy (z linii w rozmowie): do `?`.
  public var sid: String?
  public var kind: Kind
  /// Kiedy prompt wyszedł (ms); przy remisie wygrywa najstarszy.
  public var since: Double
  /// Odwrotny kierunek (Mac docelowy): agent TEGO Maca wykonuje prompt z tamtego Maca. Stan lokalny, więc kropka
  /// zostaje także bez kontaktu z tamtym Makiem.
  public var control: Bool

  public init(taskId: String?, line: Int? = nil, sid: String? = nil, kind: Kind, since: Double, control: Bool = false) {
    self.taskId = taskId
    self.line = line
    self.sid = sid
    self.kind = kind
    self.since = since
    self.control = control
  }
}

/// Co wiadomo o jednym Macu naraz.
public struct MacFacts: Equatable, Sendable {
  public var prompts: [MacPrompt]
  /// Sesje tego Maca, które czekają na zgodę (ostatni odczyt `own/{peerId}/agents`).
  public var pendingSids: Set<String>
  /// Ostatni odczyt listy agentów się udał.
  public var reachable: Bool

  public init(prompts: [MacPrompt] = [], pendingSids: Set<String> = [], reachable: Bool = true) {
    self.prompts = prompts
    self.pendingSids = pendingSids
    self.reachable = reachable
  }
}

/// Znak stanu przy znaku Maca i prompt, który niesie (klik otwiera właśnie jego).
public struct MacBandMark: Equatable, Sendable {
  public var rank: MacMarkRank
  public var since: Double
  public var taskId: String?
  public var line: Int?

  public init(rank: MacMarkRank, since: Double, taskId: String? = nil, line: Int? = nil) {
    self.rank = rank
    self.since = since
    self.taskId = taskId
    self.line = line
  }

  /// Pierwszeństwo `?` > czerwień > zieleń > pomarańcz; przy remisie najstarszy prompt, potem numer zadania (wynik
  /// nie zależy od kolejności wejścia). Bez kontaktu nie ma kropki pracy ani `?`.
  public static func pick(_ f: MacFacts) -> MacBandMark? {
    var best: MacBandMark?
    for p in f.prompts {
      let rank: MacMarkRank
      switch p.kind {
      case .working: rank = p.sid.map { f.pendingSids.contains($0) } == true ? .ask : .working
      case .answer: rank = .answer
      case .refused: rank = .refused
      }
      if !f.reachable, rank == .ask || (rank == .working && !p.control) { continue }
      let m = MacBandMark(rank: rank, since: p.since, taskId: p.taskId, line: p.line)
      if let b = best, !m.beats(b) { continue }
      best = m
    }
    return best
  }

  /// Ten znak wygrywa z `o`: wyższy stopień, przy remisie starszy, potem mniejszy numer zadania.
  public func beats(_ o: MacBandMark) -> Bool {
    if rank != o.rank { return rank > o.rank }
    if since != o.since { return since < o.since }
    return (taskId ?? "") < (o.taskId ?? "")
  }

  /// Ten sam znak w języku kliku prawej powierzchni (`RightSurface.opens`).
  public var signMark: RightSignMark {
    switch rank {
    case .working: return .working
    case .answer: return .answer
    case .refused: return .refused
    case .ask: return .needsApproval
    }
  }
}

/// Rodzaj znaku maszyny. Usługa nie mówi, jaki to Mac, więc rodzaj wynika z nazwy; bez wskazówki mini.
public enum MachineKind: String, Equatable, Sendable, CaseIterable {
  case mini, studio, laptop

  public static func guess(_ name: String) -> MachineKind {
    let n = name.lowercased()
    if n.contains("studio") { return .studio }
    if n.contains("book") || n.contains("laptop") || n.contains("mbp") { return .laptop }
    return .mini
  }
}

/// Komórka znaku Twojego Maca w pasie.
public struct MacSignCell: Equatable, Sendable {
  public var peerId: String
  /// Etykieta w znaku (`1`, `2`…; ta sama co w liście po prawej).
  public var label: String
  public var name: String
  public var kind: MachineKind
  public var mark: MacBandMark?
  public var reachable: Bool
  /// Prawa powierzchnia pokazuje teraz ten Mac (obrys jasny).
  public var open: Bool
  /// Ten Mac steruje teraz agentem tutaj: numer zadania `own-prompt` na tym Macu (klik otwiera kartę sterowania,
  /// pierwszeństwo przed podglądem własnego promptu, żeby śladu nie zgubić).
  public var control: String?

  public init(peerId: String, label: String, name: String, kind: MachineKind = .mini, mark: MacBandMark? = nil,
              reachable: Bool = true, open: Bool = false, control: String? = nil) {
    self.peerId = peerId
    self.label = label
    self.name = name
    self.kind = kind
    self.mark = mark
    self.reachable = reachable
    self.open = open
    self.control = control
  }

  /// Co otwiera klik (tabela kliku): znak stanu decyduje, a znak przygaszony bez stanu otwiera listę (`asleep`).
  /// `clears` = zielona albo czerwona gaśnie z otwarciem.
  public func click(draftToThisMac: Bool) -> (opens: RightOpens, clears: Bool) {
    RightSurface.opens(mark?.signMark ?? .none, draftToThisMac: draftToThisMac)
  }
}

/// Komórka prawego skrzydła: znak Maca, głowa osoby, której pytanie czeka, albo sowa powierzchni People.
public enum MacWingCell: Equatable, Sendable {
  case mac(MacSignCell)
  case person(MultiplayerBandAsk)
  /// Sowa (Multiplayer włączony i co najmniej jedna aktywna para z osobą): klik otwiera powierzchnię People.
  case owl(MacWingOwl)

  /// Komórka ze stanem (zostaje pierwsza, gdy miejsca brakuje): znak stanu, otwarta powierzchnia albo pytanie osoby.
  var keep: (rank: Int, since: Double)? {
    switch self {
    case let .mac(c):
      if let m = c.mark { return (m.rank.rawValue, m.since) }
      return c.open ? (0, 0) : nil
    case .person:
      // Pytanie osoby czeka na Ciebie jak `?`; czasu doręczenia znak nie niesie, więc przy remisie zostaje pierwsze.
      return (MacMarkRank.ask.rawValue, -.infinity)
    case .owl:
      // Sowa nie ustępuje miejsca: jedyne wejście do People.
      return (Int.max, -.infinity)
    }
  }
}

/// Prawe skrzydło ze znakami Maków: widoczne komórki w kolejności wejścia i `+N` na końcu.
public struct MacWing: Equatable, Sendable {
  public var cells: [MacWingCell]
  /// Ile komórek się nie zmieściło (0 = bez `+N`).
  public var more: Int
  /// Pierwszy ukryty Mac (klik w `+N` go rozwija).
  public var firstHidden: String?

  public init(cells: [MacWingCell], more: Int = 0, firstHidden: String? = nil) {
    self.cells = cells
    self.more = more
    self.firstHidden = firstHidden
  }

  /// Szerokość `n` komórek z odstępami.
  public static func cellsWidth(_ n: Int) -> CGFloat {
    n <= 0 ? 0 : CGFloat(n) * SurfaceTokens.macCell.width + CGFloat(n - 1) * SurfaceTokens.macCellGap
  }

  /// Szerokość `+N` (15 pt przy jednej cyfrze; dłuższa liczba po 7,2 pt na znak).
  public static func moreWidth(_ n: Int) -> CGFloat {
    max(SurfaceTokens.macMoreWidth, (CGFloat("+\(n)".count) * SurfaceTokens.charWidth).rounded(.up))
  }

  /// Szerokość skrzydła (nie zależy od znaków stanu).
  public var width: CGFloat {
    Self.cellsWidth(cells.count) + (more > 0 ? SurfaceTokens.macMoreGap + Self.moreWidth(more) : 0)
  }

  /// Reguła liczby znaków: wszystkie, gdy mieszczą się w budżecie; inaczej największe `k` z `+N`. Zostają najpierw
  /// komórki ze stanem (najwyższe pierwszeństwo, przy remisie najstarsze) i otwarta, potem bez stanu od strony
  /// wcięcia. Kolejność widocznych = kolejność wejścia.
  public static func layout(_ all: [MacWingCell], budget: CGFloat) -> MacWing {
    if cellsWidth(all.count) <= budget { return MacWing(cells: all) }
    var k = all.count - 1
    while k > 0, cellsWidth(k) + SurfaceTokens.macMoreGap + moreWidth(all.count - k) > budget { k -= 1 }
    struct Stated { var i: Int; var rank: Int; var since: Double }
    var stated: [Stated] = []
    for i in all.indices {
      if let s = all[i].keep { stated.append(Stated(i: i, rank: s.rank, since: s.since)) }
    }
    stated.sort { a, b in
      if a.rank != b.rank { return a.rank > b.rank }
      if a.since != b.since { return a.since < b.since }
      return a.i < b.i
    }
    var chosen = Set(stated.prefix(k).map { $0.i })
    for i in all.indices where chosen.count < k && all[i].keep == nil { chosen.insert(i) }
    let hidden = all.indices.filter { !chosen.contains($0) }
    let first = hidden.lazy.compactMap { i -> String? in if case let .mac(c) = all[i] { return c.peerId }; return nil }.first
    return MacWing(cells: all.indices.filter(chosen.contains).map { all[$0] }, more: hidden.count, firstHidden: first)
  }
}
