// Widget przy wcięciu w kierunku A „Jedna linia” (WP-MINIMAL-A: miejsce na ekranie jest
// najcenniejsze). Treść pod pasem to linie 26 pt, bez kart: po najechaniu najwyżej trzy linie w kolejności pilności
// i „More · N” (filtry projektów, reszta agentów, Recent), sam z siebie widget pokazuje jedną linię na 4 s
// (`WidgetAutoLine.swift`), a rozkłada się tylko jedna linia (pytanie albo zgoda) i dopiero po kliknięciu.
// Czysta logika: geometria (`WidgetLineLayout`, wysokość treści liczona tu co do punktu — widok jej nie zgaduje),
// pilność (`WidgetLineUrgency`) i budowa treści (`WidgetLines.body`) z `WidgetModel`, stanu interakcji
// i kontekstu kontrolera. Widok tylko rysuje. Etykiety po angielsku.
import CoreGraphics
import Foundation

// MARK: - geometria (§2)

/// Stałe kierunku A (pt). Jedno miejsce: widok rysuje z nich, wysokość treści liczy się tu.
public enum WidgetLineLayout {
  /// Dawny sufit całej skorupy razem z pasem (D2). Skorupa z listą albo kartą rośnie do `listCeiling`, prawa powierzchnia
  /// liczy dolną krawędź z tej samej skorupy (`RightSurfaceAnchor`).
  public static let shellCeiling: CGFloat = 240
  /// Sufit skorupy z listą albo kartą (razem z pasem); kontroler bierze mniejszy z tego i 80 % wysokości ekranu.
  public static let listCeiling: CGFloat = 520
  /// Część wysokości ekranu, ponad którą skorupa nie rośnie.
  public static let screenShare: CGFloat = 0.8
  /// Jedyny narzut treści bez linii: 4 + 6 = 10 pt.
  public static let padTop: CGFloat = 4
  public static let padBottom: CGFloat = 6
  /// Linia agenta, linia superagenta, nagłówek otwartej linii, linia samoczynna.
  public static let line: CGFloat = 26
  /// Linia „Listening…” (WIDGET-R4): zapas pod linią na pierścień przycisku Glauki.
  public static let listeningExtra: CGFloat = 10
  public static let lineLead: CGFloat = 18
  public static let lineTrail: CGFloat = 16
  public static let dot = SurfaceTokens.dot
  public static let gap = SurfaceTokens.dotToName
  /// Rząd znacznika „+N” w prawym dolnym rogu (fix: minimalistyczny znacznik „More” w prawym
  /// dolnym rogu): wąski rząd pod liniami zamiast wiersza 22 pt.
  public static let moreMark: CGFloat = 16
  public static let chip: CGFloat = 22
  /// Linia tekstu pytania (najwyżej 3, dłuższe z „Show more”).
  public static let questionLine: CGFloat = 18
  public static let maxQuestionLines = 3
  public static let questionGap: CGFloat = 4
  public static let questionGapTight: CGFloat = 2
  /// Wiersz opcji i wiersz głosu; odstęp między nimi.
  public static let option: CGFloat = 24
  public static let optionGap: CGFloat = 2
  public static let optionSide: CGFloat = 12
  public static let optionPad: CGFloat = 6
  public static let optionRadius: CGFloat = 7
  public static let badge: CGFloat = 16
  public static let badgeRadius: CGFloat = 4
  public static let openPadBottom: CGFloat = 6
  public static let openPadBottomTight: CGFloat = 4
  /// Pole polecenia: jedna linia mono 12 pt = 22, każda kolejna +16, najwyżej 8 (dłuższe: bez Allow, terminal).
  public static let commandField: CGFloat = 22
  public static let commandStep: CGFloat = 16
  public static let maxCommandLines = 8
  /// „Allow” / „Deny” / „Send N”.
  public static let pill: CGFloat = 22
  public static let pillPad: CGFloat = 10
  /// Pasek odliczania na dolnej krawędzi linii superagenta (w obrębie 26 pt).
  public static let countBar: CGFloat = 2
  /// Promień dolnych rogów, ten sam w spoczynku i po rozwinięciu.
  public static let radius: CGFloat = 14

  /// Najwięcej wierszy listy po najechaniu; reszta pod „› Others · N”.
  public static let maxLines = 5

  // Lista w skorupie (wspólny język powierzchni): wiersz tytułu 22 pt i 3 pt pod nim, wiersze 22 pt (39 pt przy dwóch
  // wierszach tekstu, tylko linia samoczynna; wiersze listy zawsze jeden), krawędź 14 pt, góra 0, dół 10. Linia
  // klawiszy listy (9 + 16 pt) stoi tylko przy fokusie.
  public static let row = SurfaceTokens.rowHeight
  /// Wiersz agenta w liście po najechaniu i w widoku wszystkich: nazwa 14 pt, zdanie 13 pt, licznik po prawej.
  public static let listRow: CGFloat = 34
  /// Wiersz „› Others · N” pod listą: otwiera wszystkich.
  public static let othersRow: CGFloat = 34
  /// Karta najpilniejszego w liście: 4 pt nad nią i pod nią.
  public static let inlineCardGap: CGFloat = 4
  /// Karta R2 w treści: 4 pt nad nią, 10 pt pod nią.
  public static let cardPadTop: CGFloat = 4
  public static let cardPadBottom: CGFloat = 10
  public static let rowTall: CGFloat = 39
  public static let title = SurfaceTokens.rowHeight
  public static let titleGap = SurfaceTokens.titleGap
  public static let listPadTop: CGFloat = 0
  public static let listPadBottom: CGFloat = 10
  public static let rowEdge = SurfaceTokens.rowEdge
  public static let rowHighlightRadius = SurfaceTokens.highlightRadius
  public static let rowHighlightOutset = SurfaceTokens.highlightOutset
  /// Przebieg workflowu pod wierszem agenta: 17 pt, wcięcie 14 pt.
  public static let stackRow: CGFloat = 17
  public static let stackIndent: CGFloat = 14
  /// Pole rogu: czas trzema znakami mono 12 pt (`31m`). Słowo śledzenia pod kursorem leży nakładką na końcu zdania
  /// tego jednego wiersza.
  public static let cornerSlot: CGFloat = 22
  public static var titleBlock: CGFloat { title + titleGap }
  public static var keysBlock: CGFloat { SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight }

  /// Lista w skorupie: `0 + (tytuł ? 25 : 0) + Σ wierszy + (klawisze ? 25 : 0) + 10`. Trzy wiersze z tytułem: 101 pt,
  /// pięć: 145 pt.
  public static func listHeight(rows: [CGFloat], title t: Bool, keys: Bool = false) -> CGFloat {
    listPadTop + (t ? titleBlock : 0) + rows.reduce(0, +) + (keys ? keysBlock : 0) + listPadBottom
  }

  /// Treść pod pasem najwyżej tyle (482 pt przy pasie 38 i sufcie 520).
  public static func bodyMax(band: CGFloat, ceiling: CGFloat = listCeiling) -> CGFloat {
    max(0, min(listCeiling, ceiling) - band)
  }

  /// Sufit skorupy na ekranie o wysokości `screenHeight`: `listCeiling`, ale nie więcej niż 80 % ekranu.
  public static func ceiling(screenHeight: CGFloat) -> CGFloat { min(listCeiling, (screenHeight * screenShare).rounded(.down)) }

  /// Tryb `lines`: `4 + 26 × L + (znacznik „+N” ? 16 : 0) + 6`.
  public static func linesHeight(lines: Int, more: Bool) -> CGFloat {
    padTop + line * CGFloat(max(0, lines)) + (more ? moreMark : 0) + padBottom
  }

  /// Tryb `lines` z liniami różnej wysokości (WIDGET-R4): `4 + Σ(26 | 44) + (znacznik „+N” ? 16 : 0) + 6`. Trzy linie
  /// dwuwierszowe ze znacznikiem: 4 + 132 + 16 + 6 = 158, skorupa 38 + 158 = 196 ≤ 200.
  public static func linesHeight(heights: [CGFloat], more: Bool) -> CGFloat {
    padTop + heights.reduce(0, +) + (more ? moreMark : 0) + padBottom
  }

  /// Linia samoczynna: jeden wiersz listy bez tytułu, 32 pt.
  public static var autoHeight: CGFloat { listHeight(rows: [row], title: false) }

  /// Widok wszystkich agentów: wiersz tytułu ze słowami filtrów, wiersze, drugi wiersz tytułu „recent” z jego
  /// wierszami, linia klawiszy tylko przy fokusie (przycięty do `bodyMax`; wiersze pod tytułem się wtedy przewijają).
  public static func moreHeight(visible: Int, recent: Int, keys: Bool, bodyMax: CGFloat) -> (height: CGFloat, scrolls: Bool) {
    var rows = Array(repeating: listRow, count: visible)
    if recent > 0 { rows += [titleBlock] + Array(repeating: listRow, count: recent) }
    let natural = listHeight(rows: rows, title: true, keys: keys)
    return (min(bodyMax, natural), natural > bodyMax)
  }

  /// Otwarta zgoda w języku powierzchni: `0 + (22 + 3) + 17 × c + (9 + 28) + (9 + 16) + 10`, `c` ∈ 1…3 (wiersze
  /// polecenia). Dwa wiersze: 131 pt pod pasem.
  public static func permissionHeight(commandLines c: Int) -> CGFloat {
    let n = min(maxCommandLines, max(1, c))
    return listPadTop + titleBlock + SurfaceTokens.bodyLeading * CGFloat(n)
      + SurfaceTokens.keyLineTop + SurfaceTokens.buttonHeight + keysBlock + listPadBottom
  }

  /// Otwarte pytanie w języku powierzchni: wiersz tytułu (22 + 3), pytanie ze znakiem w kolumnie (12/17, najwyżej
  /// 2 wiersze), 3 pt, opcje po jednym wierszu 17 pt, linia klawiszy (9 + 16), dół 10. Trzy opcje i pytanie w dwóch
  /// wierszach: 148 pt. Przy braku miejsca przewijają się tylko opcje (treść = `bodyMax`).
  public static func question(questionLines q: Int, options: Int, bodyMax: CGFloat) -> WidgetOpenGeometry {
    let ql = min(maxQuestionLines, max(1, q))
    let natural = listPadTop + titleBlock + SurfaceTokens.bodyLeading * CGFloat(ql + max(0, options))
      + SurfaceTokens.titleGap + keysBlock + listPadBottom
    return WidgetOpenGeometry(height: min(natural, bodyMax), questionLines: ql, questionGap: SurfaceTokens.titleGap,
                              padBottom: listPadBottom, optionsScroll: natural > bodyMax)
  }

  /// Pytanie do przeczytania z odesłaniem do terminala: ta sama karta co pytanie z odpowiedzią (opcje bez akcji, jeden
  /// gest do terminala), więc ta sama geometria.
  public static func terminalQuestion(questionLines q: Int, options: Int, bodyMax: CGFloat) -> WidgetOpenGeometry {
    question(questionLines: q, options: options, bodyMax: bodyMax)
  }

  /// Szacunek liczby linii tekstu (zanim kontroler zmierzy krojem): znaki na linię przy szerokości 400 pt.
  public static func estimateLines(_ s: String, perLine: Int, max m: Int) -> Int {
    let n = s.split(separator: "\n", omittingEmptySubsequences: false)
      .reduce(0) { $0 + max(1, Int((Double($1.count) / Double(perLine)).rounded(.up))) }
    return min(m, max(1, n))
  }
  public static let questionCharsPerLine = 52
  public static let commandCharsPerLine = 50
}

/// Geometria otwartego pytania (z reguły ciasnej).
public struct WidgetOpenGeometry: Equatable, Sendable {
  public var height: CGFloat
  public var questionLines: Int
  public var questionGap: CGFloat
  public var padBottom: CGFloat
  /// Treść ma `bodyMax`: nagłówek i pytanie stoją, przewijają się tylko opcje.
  public var optionsScroll: Bool
}

// MARK: - linia

/// Co robi klik w linię (§4.3).
public enum WidgetLineAction: Equatable, Sendable {
  /// Terminal agenta.
  case terminal(String)
  /// Rozłożenie linii (pytanie albo zgoda).
  case open(String)
  /// Zwykła lista (linia powrotu, notka).
  case lines
  case none
}

/// Pinezka pod kursorem (D5): jedyna kontrolka linii.
public enum WidgetLineControl: Equatable, Sendable { case follow }

/// Stan pinezki linii.
public enum WidgetLinePin: Equatable, Sendable {
  /// Nieśledzony: obrys (klik = Follow).
  case off
  /// Śledzony wprost: pełna w `cu` (klik = Unfollow).
  case on
  /// Śledzony przez grupę: przygaszona pełna (klik = Follow wprost), podpowiedź „Following via {group}”.
  case via(String)
}

/// Licznik linii powrotu („1 waiting”).
public struct WidgetBackCount: Equatable, Sendable {
  public var text: String
  public var hue: WidgetHue
  public init(text: String, hue: WidgetHue) {
    self.text = text
    self.hue = hue
  }
}

/// Jedna linia 26 pt: kropka · nazwa · zdanie · róg.
public struct WidgetLine: Equatable, Sendable, Identifiable {
  public enum Kind: Equatable, Sendable {
    case agent
    /// Koniec ważnego workflowu (linia samoczynna, §4.7).
    case end
    /// Powrót po nieobecności (§4.8).
    case back
    /// Szara linia bez nazwy (notka, „No agents yet.”, łącze).
    case note
  }

  public var id: String
  public var kind: Kind
  public var agentId: String?
  public var name: String
  public var hue: WidgetHue
  /// Kropka przygaszona (bezczynny, zniknięty).
  public var dimDot = false
  /// Agent z włączonym auto: niebieska obwódka kropki.
  public var autoRing = false
  public var sentence: String
  /// Zdanie w `tx` (agent czeka); inaczej `tx2`. Notka: `dim`.
  public var strong = false
  public var dimSentence = false
  /// Polecenie zgody w `dim` po zdaniu („Allow Bash?” + polecenie).
  public var command: String?
  public var corner: String?
  /// Stare pytanie z Recent: cała linia 50 % krycia.
  public var faded = false
  /// Ranga pilności (0 = najpilniejszy).
  public var rank = 5
  public var action: WidgetLineAction = .none
  public var pin: WidgetLinePin = .off
  /// Akcja tekstowa „Set goal” (auto bez celu, §4.9).
  public var setGoal = false
  /// Linia powrotu: liczniki z kropkami.
  public var counts: [WidgetBackCount] = []
  /// Linia mignie raz (`blink`) w swoim miejscu, gdy jej agent dał alarm przy rozwiniętej skorupie.
  public var blink = false
  /// Agent zniknął przy rozwiniętej skorupie (zamknięty, schowany, wyszedł z listy): linia zostaje w swoim miejscu
  /// wyszarzona do zwinięcia (`WidgetLineFreeze`), bez akcji i bez pinezki.
  public var gone = false
  /// Wiersz źródłowy (stan, pytanie, zgoda, wysyłka).
  public var row: WidgetListRow?
  /// Pełna nazwa agenta do podpowiedzi po najechaniu, gdy reguła nazwy ją skróciła; nil = nazwa pokazana w całości.
  public var fullName: String? {
    guard let r = row else { return nil }
    let full = WidgetLineText.flatten(r.displayName)
    return full == name ? nil : full
  }
  /// WIDGET-R4: linia dwuwierszowa (44 pt) — zdanie zawinięte do dwóch wierszy.
  public var tall = false
  /// Wiersz listy (34 pt): lista po najechaniu i widok wszystkich; linia samoczynna zostaje 22 pt.
  public var listRow = false
  /// Linia może urosnąć do dwóch wierszy (czeka, błąd, nieobejrzany koniec).
  public var allowTall = false
  /// Pełne zdanie przed dopasowaniem do wierszy (`WidgetLines.shape`).
  public var full: String?
  /// Glif przed zdaniem: ptaszek (skończył) albo krzyżyk (porażka workflowu).
  public var glyph: WidgetLineGlyph?
  /// Pracujący workflow: mini-pasek postępu z „x/y” zamiast zdania.
  public var progress: WidgetLineProgress?
  /// przebiegi śledzonego agenta (≥ 2) jako stos mini-wierszy 18 pt pod nazwą.
  public var stack: [WidgetWorkflowMini] = []
  /// Liczba mini-wierszy stosu (z „+N”); 0 = bez stosu. Zamrożenie trzyma tę liczbę, treść się odświeża.
  public var stackRows = 0
  /// Wiersz pochodzenia pod agentem (Mac docelowy): agent wykonuje prompt z innego Twojego Maca.
  public var origin: WidgetLineOrigin?

  public init(id: String, kind: Kind, agentId: String? = nil, name: String = "", hue: WidgetHue = .dim,
              sentence: String = "") {
    self.id = id
    self.kind = kind
    self.agentId = agentId
    self.name = name
    self.hue = hue
    self.sentence = sentence
  }

  /// Wiersz agenta bez wiersza pochodzenia i przebiegów: 22 pt (linia samoczynna), 34 pt (wiersz listy), 39 pt (dwa
  /// wiersze tekstu).
  public var headHeight: CGFloat {
    tall ? WidgetLineLayout.rowTall : (listRow ? WidgetLineLayout.listRow : WidgetLineLayout.row)
  }

  /// Wysokość wiersza plus wiersz pochodzenia (22 pt) i przebiegi workflowu (17 pt na wiersz).
  public var height: CGFloat {
    headHeight + (origin != nil ? WidgetLineLayout.row : 0) + CGFloat(stackRows) * WidgetLineLayout.stackRow
  }

  /// Treść stosu w jego wierszach (przebiegi, „+N”, puste wiersze zamrożonego stosu).
  public var stackFit: WidgetWorkflowFit { WidgetWorkflowStack.fit(stack, rows: stackRows) }

  /// D5: pod kursorem jest tylko pinezka Follow — w każdym stanie i przy każdym demonie.
  public var hoverControls: [WidgetLineControl] { kind == .agent && !gone ? [.follow] : [] }

  /// Linia się rozkłada (pytanie albo zgoda).
  public var opens: Bool { if case .open = action { return true }; return false }

  public static func note(_ text: String, id: String = "note") -> WidgetLine {
    var l = WidgetLine(id: id, kind: .note, sentence: text)
    l.dimSentence = true
    return l
  }
}

/// Glif przed zdaniem linii (WIDGET-R4), rysowany kształtem, nie emoji.
public enum WidgetLineGlyph: String, Equatable, Sendable { case check, cross }

/// Wiersz pochodzenia pod agentem na Macu docelowym: znak sterującego Maca, `From <Mac>`, po prawej zegar tury albo
/// `waiting`. Jest przyciskiem: klik otwiera kartę sterowania zadania `taskId` (jak klik w znak w pasie). Nie liczy
/// się jako agent.
public struct WidgetLineOrigin: Equatable, Sendable {
  public var taskId: String
  /// Nazwa sterującego Maca (już oczyszczona).
  public var mac: String
  /// Etykieta w znaku (ta sama co w pasie).
  public var label: String
  public var kind: MachineKind
  /// `m:ss` od początku tury albo `waiting` (prompt przyjęty, jeszcze niewpisany).
  public var value: String

  public init(taskId: String, mac: String, label: String, kind: MachineKind, value: String) {
    self.taskId = taskId
    self.mac = mac
    self.label = label
    self.kind = kind
    self.value = value
  }

  public var text: String { "From \(mac)" }
}

/// Mini-pasek postępu pracującego workflowu w linii (WIDGET-R4): „2/4” i wypełnienie jak w pasie.
public struct WidgetLineProgress: Equatable, Sendable {
  public var label: String
  public var fraction: Double
  /// „×N” — agent ma N przebiegów; nil = jeden.
  public var times: Int?
  /// Nazwa workflowu („ci-matrix”); nil = zadania agenta.
  public var name: String?
  /// Fazy („phase 2 of 4”); false = zadania albo pod-agenci („3 of 5”).
  public var phases: Bool
  public init(label: String, fraction: Double, times: Int? = nil, name: String? = nil, phases: Bool = false) {
    self.label = label
    self.fraction = min(1, max(0, fraction))
    self.times = times
    self.name = name
    self.phases = phases
  }

  /// Faza jako tekst w zdaniu wiersza, bez paska: `ci-matrix · phase 2 of 4`, `3 of 5 tasks`, `web-app · 2 workflows`
  /// przy kilku przebiegach (przebiegi stoją wtedy pod wierszem albo w podpowiedzi).
  public var text: String {
    if let t = times, t > 1 { return "\(t) workflows" }
    let of = WidgetLineProgress.of(label)
    if phases { return (name.map { "\($0) · " } ?? "") + "phase " + of }
    return (name.map { "\($0) · " } ?? "") + of + (name == nil ? " tasks" : "")
  }

  /// „2/4” → „2 of 4”.
  public static func of(_ label: String) -> String {
    let p = label.split(separator: "/")
    return p.count == 2 ? "\(p[0]) of \(p[1])" : label
  }
}

/// „More · N” (§3.3).
public struct WidgetMoreLine: Equatable, Sendable {
  public var count: Int
  /// Wśród niepokazanych ktoś czeka albo ma błąd: bursztynowa kropka przed tekstem.
  public var waiting: Bool
  /// Nazwa aktywnego filtra (po prawej, `dim`); nil = „All”.
  public var filter: String?
  /// Szuflada „Others” rozwinięta pod listą (szewron w dół).
  public var open = false
  /// Pełna nazwa (podpowiedź, VoiceOver).
  public var title: String { "More · \(count)" }
  /// Wiersz pod listą przy jednym Macu.
  public var others: String { "Others · \(count)" }
  /// Znacznik w prawym dolnym rogu: „+9”, przy aktywnym filtrze „repo +9”.
  public var mark: String { (filter.map { "\($0) " } ?? "") + "+\(count)" }

  public init(count: Int, waiting: Bool, filter: String? = nil) {
    self.count = count
    self.waiting = waiting
    self.filter = filter
  }
}

/// Widok „More” (§4.4).
public struct WidgetMoreView: Equatable, Sendable {
  /// Chipy projektów; nil = < 2 projektów albo stary demon (etykieta „All agents”).
  public var chips: WidgetChipRow?
  public var rows: [WidgetLine]
  public var recent: [WidgetLine]
  public var tidyable: Int
  public var scrolls: Bool
  public var recentTitle: String { "recent" }
}

/// Wiersz tytułu listy w skorupie.
public struct WidgetListTitle: Equatable, Sendable {
  public static let thisMac = "this Mac"
  /// Nazwa wiersza tytułu widoku wszystkich agentów przy jednym Macu.
  public static let allAgents = "Agents"
  public var name = WidgetListTitle.thisMac

  /// Liczba Maków, z których lista ma agentów: ten Mac i każdy inny Mac, który steruje agentem z listy (ślad
  /// pochodzenia wiersza). Sparowany Mac bez agenta w liście (także nieosiągalny) się nie liczy, więc wiersz
  /// „this Mac” stoi tylko przy agentach z więcej niż jednego Maca.
  public static func macCount(trails: [String: WidgetLineOrigin], agents: Set<String>) -> Int {
    1 + Set(trails.filter { agents.contains($0.key) }.values.map(\.label)).count
  }

  /// Pokazanych i wszystkich agentów.
  public var shown: Int
  public var total: Int
  /// Wśród niepokazanych ktoś czeka albo ma błąd (bursztynowa kropka przy liczniku).
  public var waiting: Bool

  public init(shown: Int, total: Int, waiting: Bool) {
    self.shown = shown
    self.total = total
    self.waiting = waiting
  }

  /// Klik w licznik pokazuje wszystkich (część się nie zmieściła).
  public var opensAll: Bool { shown < total }
  /// `3 of 8`, gdy nie mieszczą się wszyscy; inaczej `5 agents`, `1 agent`, `no agents`.
  public var counter: String { opensAll ? "\(shown) of \(total)" : WidgetListTitle.agents(total) }

  public static func agents(_ n: Int) -> String { n == 0 ? "no agents" : (n == 1 ? "1 agent" : "\(n) agents") }

  /// Szerokość, którą w wierszu tytułu (już bez krawędzi) zajmują „this Mac” i licznik `N agents`: znaki × 7,2, dwa
  /// odstępy po 8 i wcięcie słów filtrów 4 pt (słowa filtrów dostają resztę).
  public static func reserved(total: Int) -> CGFloat {
    CGFloat(thisMac.count + agents(total).count) * SurfaceTokens.charWidth + 2 * SurfaceTokens.dotToName + filtersLead
  }
  public static let filtersLead: CGFloat = 4
}

/// Rozłożona linia (pytanie albo zgoda, §4.5, §4.6) albo pytanie aplikacji (`appAsk`, karta „modularOS asks”).
public struct WidgetOpenLine: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case question(WidgetAgentQuestion)
    case permission(WidgetPermission)
    /// Pytanie aplikacji: kartę dokłada aplikacja lokalnie (`AppAskDesk`), nie lista `asks` usługi. Bez klawiszy.
    case appAsk(AppAsk)
  }

  public var line: WidgetLine
  public var row: WidgetListRow
  public var content: Content
  /// Pytanie: geometria z reguły ciasnej. Zgoda: liczba linii polecenia.
  public var geometry: WidgetOpenGeometry
  public var commandLines: Int
  public var height: CGFloat
  /// Zgoda: polecenie w wierszach karty i czy widać całe (`WidgetOpenCard.command`); pytanie: nil.
  public var command: WidgetOpenCard.Command? = nil
  /// Karta R2: wiersze pytania, kafle, blok polecenia (`R2CardLayout.geometry`).
  public var card = WidgetCardGeometry()
  /// Pytanie aplikacji: wszystko, co karta rysuje (nil przy pytaniu i zgodzie agenta).
  public var ask: AppAskFace? = nil
}

/// Linia superagenta w widoku (§4.9).
public struct SuperagentLine: Equatable, Sendable {
  public var state: SuperagentLineState
  /// Notka (4 s) w miejscu zdania. W odliczaniu nigdy: linia niesie wtedy prompt („Deck ← tekst”), a notka za
  /// prefiksem „Deck ←” czytałaby się jak prompt wysyłany do Decka — kontroler wstrzymuje ją do
  /// końca odliczania.
  public var note: String?

  public init(state: SuperagentLineState, note: String?) {
    self.state = state
    self.note = state.fireAt == nil ? note : nil
  }
}

/// Ramka wiersza w przewijanym oknie (szuflada „Others”, widok wszystkich agentów). Przewijanie przycina rysunek, ale
/// nie ramki geometrii: wiersz przewinięty poza okno zgłaszałby ramkę nad widocznymi wierszami i kursor albo prawy klik
/// trafiałby w agenta, którego nie widać. Kursor liczy więc tylko część wiersza widoczną w oknie; okno jeszcze
/// niezmierzone albo wiersz całkiem poza nim = brak ramki.
public enum WidgetRowClip {
  public static func visible(_ frame: CGRect, window: CGRect?) -> CGRect? {
    guard let window else { return nil }
    let v = frame.intersection(window)
    return v.isNull || v.isEmpty ? nil : v
  }
}

/// Treść rozwiniętej skorupy w kierunku A.
public struct WidgetLinesBody: Equatable, Sendable {
  public enum Mode: Equatable, Sendable {
    case lines
    case more
    case open(String)
    case auto
  }

  public var mode: Mode
  /// Tryb `lines`: linie agentów (bez superagenta).
  public var lines: [WidgetLine] = []
  /// Linia superagenta (pierwsza z trzech) — w trybie `lines` i jako linia samoczynna odliczania.
  public var superLine: SuperagentLine?
  /// Etap 3: wiersze agenta, który odpowiada innym (najwyżej `MPRunLine.shown`, reszta jako `mpRunsMore`); nie zabierają
  /// miejsc agentom.
  public var mpRuns: [MPRunLine] = []
  public var mpRunsMore = 0
  public var more: WidgetMoreLine?
  /// Tryb `lines` przy rozwiniętej szufladzie „Others”: pozostali agenci pod wierszem „Others”, w kolejności demona.
  public var drawer: [WidgetLine] = []
  /// Wysokość szuflady (pod sufitem); `drawerScrolls` = nie mieści się cała i przewija się w środku.
  public var drawerHeight: CGFloat = 0
  public var drawerScrolls = false
  /// Szara linia bez agenta w miejscu „More · N” (4 s) albo jako ostatnia linia, gdy „More” nie ma.
  public var looseNote: String?
  public var moreView: WidgetMoreView?
  public var open: WidgetOpenLine?
  /// Tryb `auto`: linia samoczynna (nil przy odliczaniu — wtedy `superLine`).
  public var auto: WidgetLine?
  /// Linia pod kursorem (pinezka).
  public var hoverId: String?
  /// „Keep open” z menu.
  public var keepOpen = false
  /// Wysokość treści pod pasem (dokładna, z MOCore).
  public var height: CGFloat = 0

  public init(mode: Mode) { self.mode = mode }

  /// Wszystkie linie agentów w kolejności rysowania (do ramek najechania i prawego kliku).
  public var drawnLines: [WidgetLine] {
    switch mode {
    case .lines: return lines + drawer
    case .more: return (moreView?.rows ?? []) + (moreView?.recent ?? [])
    case .open: return open.map { [$0.line] } ?? []
    case .auto: return auto.map { [$0] } ?? []
    }
  }

  public func line(_ id: String) -> WidgetLine? { drawnLines.first { $0.id == id } }

  /// Wiersz tytułu nad listą: „this Mac” po lewej, po prawej licznik (`3 of 8` albo `5 agents`).
  public var title: WidgetListTitle?
  /// Linia klawiszy listy (tylko przy fokusie, czyli z kursorem nad skorupą, i z włączonymi legendami klawiszy).
  public var keys: Bool = false
  /// Tryb `lines`: wiersz, który stoi w liście jako karta (najpilniejszy z pytaniem albo zgodą); jego karta w `open`.
  public var inlineCardId: String?
  /// Legendy klawiszy włączone w ustawieniach (domyślnie nie): bez nich karta nie ma linii klawiszy, skróty działają.
  public var hints: Bool = false
  /// Dodatek dyktowania włączony: mikrofon w karcie pytania.
  public var dictation: Bool = false
}

// MARK: - pilność (§3.2)

public enum WidgetLineUrgency {
  /// Ranga linii (niższa = wyżej). Skończony po krótkiej turze stoi za pracującym nawet nieobejrzany.
  public static func rank(_ row: WidgetListRow, unseenDone: Bool, autoAttention: Bool) -> Int {
    if autoAttention { return 0 }
    switch row.state {
    case .question, .permission, .waiting: return 0
    case .failed: return 1
    case .done: return unseenDone && !row.shortTurn ? 2 : 4
    case .working: return 3
    case .idle: return 5
    }
  }

  /// Kolejność: ranga; remisy w 0–1 najdłużej czekający, w 2 najnowszy, w 3–5 śledzony wprost, potem kolejność demona.
  public static func sorted(_ lines: [WidgetLine], lastActive: (String) -> Double?, followed: (String) -> Bool,
                            order: (String) -> Int) -> [WidgetLine] {
    lines.enumerated().sorted { l, r in
      let a = l.element, b = r.element
      if a.rank != b.rank { return a.rank < b.rank }
      let ia = a.agentId ?? a.id, ib = b.agentId ?? b.id
      switch a.rank {
      case 0, 1:
        let ta = lastActive(ia) ?? .infinity, tb = lastActive(ib) ?? .infinity
        if ta != tb { return ta < tb }
      case 2:
        let ta = lastActive(ia) ?? -.infinity, tb = lastActive(ib) ?? -.infinity
        if ta != tb { return ta > tb }
      default:
        let fa = followed(ia), fb = followed(ib)
        if fa != fb { return fa }
        let oa = order(ia), ob = order(ib)
        if oa != ob { return oa < ob }
      }
      return l.offset < r.offset
    }.map(\.element)
  }
}

// MARK: - zamrożenie listy

/// Kolejność i skład linii, gdy człowiek jest w rozwiniętej skorupie (lista nie przeskakuje pod kursorem, żeby dało
/// się kliknąć agenta). Demon odświeża dane co 1–2 s,
/// a pilność zmienia się pod kursorem — dlatego pierwsze narysowanie ustala wiersze i ich miejsca, a kolejne
/// budowy biorą z modelu tylko treść (kropka, zdanie, róg). Nowy agent i świeżo pilny (także nowe pytanie spoza
/// widocznych) idą do „More · N” (bursztynowa kropka przy „More” i kropka w pasie); zniknięty zostaje wyszarzony.
/// Zwinięcie skorupy kasuje zamrożenie, więc następne najechanie liczy ranking od nowa.
public struct WidgetLineFreeze: Equatable, Sendable {
  /// Tryb `lines`: linie agentów w zamrożonej kolejności (ostatnia znana treść — na wypadek zniknięcia).
  public var lines: [WidgetLine]?
  /// Widok „More”: lista i Recent w zamrożonej kolejności (dopóki widok jest otwarty).
  public var moreRows: [WidgetLine]?
  public var moreRecent: [WidgetLine]?

  public init() {}

  public var isEmpty: Bool { lines == nil && moreRows == nil && moreRecent == nil }

  /// Zamrożenie obowiązuje przy rozwiniętej skorupie. Przy „Keep open” tylko z kursorem nad skorupą — skorupa
  /// otwarta na stałe bez kursora to podgląd, który ma żyć (inaczej nowy agent nie wszedłby do linii godzinami).
  public static func holds(expanded: Bool, keepOpen: Bool, cursorOver: Bool) -> Bool {
    expanded && (!keepOpen || cursorOver)
  }

  /// Zapamiętuje to, co właśnie narysowano. Pierwsze narysowanie ustala układ; kolejne (już z zamrożeniem) mają ten
  /// sam układ, więc odświeżają tylko ostatnią znaną treść. Notki („No agents yet.”, łącze) niczego nie zamrażają.
  /// Powrót z „More” do linii zwalnia zamrożenie widoku „More” (następne otwarcie liczy je od nowa).
  public mutating func hold(_ b: WidgetLinesBody?) {
    guard let b else { return }
    switch b.mode {
    case .lines:
      moreRows = nil
      moreRecent = nil
      guard b.lines.allSatisfy({ $0.kind == .agent }), !b.lines.isEmpty || b.more != nil else { return }
      lines = b.lines.map { var l = $0; l.blink = false; return l }
    case .more:
      guard let mv = b.moreView else { return }
      moreRows = mv.rows
      moreRecent = mv.recent
    case .open, .auto:
      break
    }
  }
}

// MARK: - kontekst kontrolera

/// Notka po kliknięciu (§4.10): dotycząca agenta podmienia zdanie jego linii, bez agenta — szara linia.
public struct WidgetNote: Equatable, Sendable {
  public var text: String
  public var agentId: String?
  public init(text: String, agentId: String? = nil) {
    self.text = text
    self.agentId = agentId
  }
}

// MARK: - budowa

public enum WidgetLines {
  public static let noAgents = "No agents yet. Press + to start one."
  public static let finishedText = "Finished"
  public static let waitingText = "Waiting for you"
  /// Jedyny gest karty pytania, na które odpowiada się w terminalu: otwiera terminal tej sesji.
  public static let answerInTerminal = "answer in terminal"

  /// Treść kierunku A. `reason` nil = spoczynek (bez treści).
  public static func body(model m: WidgetModel, interaction i: WidgetInteraction, link: AgentsLink,
                          follow: WidgetFollowState?, r3: WidgetR3Context, keepOpen: Bool) -> WidgetLinesBody {
    let bodyMax = WidgetLineLayout.bodyMax(band: r3.bandHeight, ceiling: r3.ceiling)
    let all = agentLines(model: m, interaction: i, follow: follow, r3: r3)
    let superLine = link == .up ? r3.superagent.flatMap { v in
      SuperagentLineState.make(v).map { SuperagentLine(state: $0, note: r3.superNote) }
    } : nil

    // WIDGET-R4: Glauka słucha (przycisk Glauki) — jedna linia „Listening…” z transkrypcją na żywo, ponad każdym
    // innym trybem (powód `listening` trzyma skorupę, dopóki trwa nagranie).
    if let heard = r3.listening, link == .up {
      var b = WidgetLinesBody(mode: .auto)
      b.keepOpen = keepOpen
      b.auto = listeningLine(heard)
      // +10 pt pod linią: pulsujący pierścień garbu (28 + 2 × 3 pt, rośnie do ×1,22) nie wchodzi na transkrypcję.
      b.height = WidgetLineLayout.autoHeight + WidgetLineLayout.listeningExtra
      return b
    }

    // Linia samoczynna.
    if i.mode == .auto, let k = r3.autoLine {
      var b = WidgetLinesBody(mode: .auto)
      b.keepOpen = keepOpen
      b.height = WidgetLineLayout.autoHeight
      switch k {
      case .countdown:
        b.superLine = superLine
        if superLine == nil { b.auto = WidgetLine.note("Auto") }
      case let .alarm(id):
        b.auto = all.byId[id] ?? WidgetLine.note(waitingText)
      case let .end(endId, rowId):
        if let e = m.workflowEnds?.first(where: { $0.id == endId }) { b.auto = endLine(e, row: m.rows[e.rowId]) }
        else { b.auto = all.byId[rowId] ?? WidgetLine.note(finishedText) }
      case let .back(awayId):
        b.auto = backLine(m.away?.id == awayId ? m.away : nil, awayId: awayId)
      case let .note(text, agentId):
        b.auto = noteLine(text, agentId: agentId, lines: all.byId, model: m)
      case let .superNote(text):
        var l = WidgetLine(id: "super-note", kind: .note, name: "Auto", hue: .dim, sentence: text)
        l.action = .lines
        l.autoRing = true
        b.auto = l
      }
      b.hoverId = i.hoverRow.flatMap { b.auto?.id == $0 ? $0 : nil }
      b.height = WidgetLineLayout.listHeight(rows: [b.superLine != nil && b.auto == nil ? WidgetLineLayout.line
                                                     : (b.auto?.height ?? WidgetLineLayout.row)], title: false)
      return b
    }

    // Rozłożona linia.
    if case let .open(id) = i.mode, link == .up, let line = all.byId[id], line.opens, let row = line.row {
      var b = WidgetLinesBody(mode: .open(id))
      b.keepOpen = keepOpen
      b.open = openLine(line, row: row, r3: r3, bodyMax: bodyMax)
      b.height = b.open?.height ?? WidgetLineLayout.autoHeight
      b.hints = r3.keyHints
      b.dictation = r3.dictation
      return b
    }

    // Widok „More”.
    if i.mode == .more, link == .up, m.mine != nil {
      var b = WidgetLinesBody(mode: .more)
      b.keepOpen = keepOpen
      let mv = moreView(model: m, interaction: i, lines: all, r3: r3, bodyMax: bodyMax)
      b.moreView = mv.view
      b.keys = r3.listFocus && r3.keyHints
      b.title = WidgetListTitle(shown: all.universe.count, total: all.universe.count, waiting: false)
      b.title?.name = WidgetListTitle.allAgents
      b.height = mv.height
      b.hoverId = i.hoverRow.flatMap { id in b.line(id)?.gone == true ? nil : id }
      return b
    }

    // Linie.
    var b = WidgetLinesBody(mode: .lines)
    b.keepOpen = keepOpen
    switch link {
    case .down:
      b.lines = [WidgetLine.note(RemarkModel.Template.down, id: "link")]
      b.height = WidgetLineLayout.listHeight(rows: [WidgetLineLayout.row], title: false)
      return b
    case .connecting:
      b.lines = [WidgetLine.note(RemarkModel.Template.connecting, id: "link")]
      b.height = WidgetLineLayout.listHeight(rows: [WidgetLineLayout.row], title: false)
      return b
    case .up:
      break
    }
    b.superLine = superLine
    b.mpRuns = Array(r3.mpRuns.prefix(MPRunLine.shown))
    b.mpRunsMore = max(0, r3.mpRuns.count - MPRunLine.shown)
    var shown: [WidgetLine]
    if let held = i.freeze.lines {
      // Rozwinięta skorupa: te same linie w tych samych miejscach, świeża tylko treść; zniknięty agent zostaje
      // wyszarzony, nowy i świeżo pilny idą do „More · N” (lista nie przeskakuje).
      // Każdy wiersz listy ma jeden wiersz tekstu (22 pt), także zamrożony: treść dopasowuje się wielokropkiem.
      // liczba mini-wierszy stosu też zamrożona (treść stosu się odświeża, wiersze nie skaczą).
      // Wiersz pochodzenia też: nowy ślad nie wchodzi pod kursor, kończący się zostaje do zwinięcia.
      shown = held.map { h in
        all.byId[h.id].map { var x = $0; x.stackRows = h.stackRows; x.origin = h.origin == nil ? nil : (x.origin ?? h.origin)
                             x.listRow = true
                             return shape(x, forced: false) } ?? gone(h)
      }
    } else {
      let k = superLine == nil ? WidgetLineLayout.maxLines : WidgetLineLayout.maxLines - 1
      shown = all.chosen(k)
      // Linia superagenta zabiera jedno z trzech miejsc. Gdy pod „More” zostałby jeden agent z listy (bez filtra),
      // pokazujemy jego linię (26 pt) zamiast „More · 1” (22 pt): +4 pt, jedno kliknięcie mniej, nadal ≤ 3 linie
      // agentów. Jedyny niepokazany kandydat = wszyscy kandydaci, każdy w swoim miejscu kolejności.
      if superLine != nil, all.filterName == nil {
        let hidden = all.universe.filter { id in !shown.contains { $0.id == id } }
        if hidden.count == 1, all.candidates.contains(where: { $0.id == hidden[0] }) { shown = all.chosen(k + 1) }
      }
      // Wiersze listy równe, po jednym wierszu tekstu (22 pt): za długie zdanie kończy się wielokropkiem, całość
      // pokazuje rozłożona karta albo terminal.
      shown = shown.map { var x = shape($0, forced: false); x.listRow = true; return x }
      // stosy przebiegów w granicach sufitu (pierwsze narysowanie; potem trzyma zamrożenie).
      let more = all.universe.count > shown.count
      let fixed = (superLine != nil ? WidgetLineLayout.line : 0) + (r3.note != nil ? WidgetLineLayout.row : 0)
        + CGFloat(b.mpRuns.count) * WidgetLineLayout.line
        + (more ? WidgetLineLayout.othersRow : 0)
      shown = fitStacks(shown, bodyMax: bodyMax - fixed, more: more)
    }
    b.lines = shown.map { l in
      var x = l
      x.blink = i.blink.contains(l.id)
      return x
    }
    let shownIds = Set(shown.filter { !$0.gone }.map(\.id))
    let rest = all.universe.filter { !shownIds.contains($0) }
    if !rest.isEmpty {
      let waiting = rest.contains { (all.byId[$0]?.rank ?? 5) <= 1 }
      b.more = WidgetMoreLine(count: rest.count, waiting: waiting, filter: all.filterName)
    }
    // Szuflada „Others”: pozostali agenci pod listą, w kolejności demona (nie pilności), żeby nie przeskakiwali.
    var drawer: [WidgetLine] = []
    if i.othersOpen, b.more != nil {
      b.more?.open = true
      drawer = rest.compactMap { all.byId[$0] }.map { l in
        var x = shape(l, forced: false)
        x.listRow = true
        x.stackRows = 0
        x.blink = i.blink.contains(l.id)
        return x
      }
    }
    // Notka bez agenta: w miejscu „More” (bez zmiany wysokości) albo jako ostatnia linia.
    if let n = r3.note, n.agentId == nil || all.byId[n.agentId!] == nil || !shownIds.contains(n.agentId!) {
      b.looseNote = n.text
    }
    if b.lines.isEmpty && superLine == nil && b.more == nil && b.looseNote == nil && b.mpRuns.isEmpty {
      b.lines = [WidgetLine.note(noAgents, id: "empty")]
    }
    b.hints = r3.keyHints
    b.dictation = r3.dictation
    // Lista bez wiersza tytułu (także przy kilku Makach): resztę zwija wiersz „› Others · N” pod listą.
    var heights = b.lines.map(\.height)
    if superLine != nil { heights.append(WidgetLineLayout.line) }
    heights += b.mpRuns.map { _ in WidgetLineLayout.line }
    if b.looseNote != nil { heights.append(WidgetLineLayout.row) }
    if b.title == nil, b.more != nil { heights.append(WidgetLineLayout.othersRow) }
    // Szuflada dostaje najmniej jeden wiersz przed kartą, resztę miejsca pod sufitem po niej.
    let drawerFull = drawer.map(\.height).reduce(0, +)
    let drawerMin = min(drawerFull, drawer.first?.height ?? 0)
    // Najpilniejszy (pytanie albo zgoda do odpowiedzi we wcięciu) stoi w liście jako karta, w swoim miejscu kolejności;
    // reszta wierszy pod nią. Karta dostaje miejsce, które zostaje pod sufitem.
    if let k = b.lines.firstIndex(where: { $0.kind == .agent && $0.rank == 0 && $0.opens && !$0.gone && $0.row != nil }),
       let row = b.lines[k].row {
      let rest = WidgetLineLayout.listHeight(rows: heights, title: b.title != nil) - heights[k] + drawerMin
      let gaps = 2 * WidgetLineLayout.inlineCardGap
      if let o = cardLine(b.lines[k], row: row, r3: r3, room: bodyMax - rest - gaps) {
        b.open = o
        b.inlineCardId = o.line.id
        heights[k] = gaps + o.card.card
      }
    }
    if !drawer.isEmpty {
      let room = max(drawerMin, bodyMax - WidgetLineLayout.listHeight(rows: heights, title: b.title != nil))
      b.drawer = drawer
      b.drawerHeight = min(drawerFull, room)
      b.drawerScrolls = drawerFull > b.drawerHeight
      heights.append(b.drawerHeight)
    }
    b.height = min(bodyMax, WidgetLineLayout.listHeight(rows: heights, title: b.title != nil))
    b.hoverId = i.hoverRow.flatMap { id in b.drawnLines.contains { $0.id == id && !$0.gone } ? id : nil }
    return b
  }

  /// Najpilniejszy agent z pytaniem albo zgodą do odpowiedzi we wcięciu (pierwszy kandydat listy z rangą 0, który się
  /// rozkłada); nil = nikt nie czeka na odpowiedź w karcie. Najechanie otwiera jego kartę od razu.
  public static func urgentCard(model m: WidgetModel, interaction i: WidgetInteraction, follow: WidgetFollowState?,
                                r3: WidgetR3Context) -> String? {
    agentLines(model: m, interaction: i, follow: follow, r3: r3).candidates
      .first { $0.rank == 0 && $0.opens && !$0.gone && $0.row != nil }?.id
  }

  /// Linia klawiszy widoku wszystkich agentów: `clear finished` (gdy jest co sprzątać), po prawej `‹ back`. Każda pozycja
  /// jest przyciskiem.
  public static let clearFinished = GlaukaSurface.Key("", "clear finished")
  public static let backKey = GlaukaSurface.Key("‹", "back")
  public static func listKeys(tidyable: Int) -> GlaukaKeyLine {
    GlaukaKeyLine(tidyable > 0 ? [clearFinished] : [], [backKey])
  }

  /// skraca stosy, aż linie zmieszczą się pod sufitem — zawsze najwyższy stos o jeden mini-wiersz
  /// (3 + „+N” → 2 + „+N” → 1 + „+N” → bez stosu: mini-pasek z „×N”).
  public static func fitStacks(_ lines: [WidgetLine], bodyMax: CGFloat, more: Bool) -> [WidgetLine] {
    var out = lines
    func total() -> CGFloat { WidgetLineLayout.listHeight(rows: out.map(\.height), title: false) }
    while total() > bodyMax, let i = out.indices.filter({ out[$0].stackRows > 0 }).max(by: { out[$0].stackRows < out[$1].stackRows }) {
      out[i].stackRows = out[i].stackRows <= 2 ? 0 : out[i].stackRows - 1
    }
    return out
  }

  /// Wiersze stosu na starcie: wszystkie przebiegi do 3, więcej = 3 + „+N”.
  public static func stackRows(_ n: Int) -> Int {
    n < 2 ? 0 : (n <= WidgetWorkflowStack.listMax ? n : WidgetWorkflowStack.listMax + 1)
  }

  /// Linia agenta, który zniknął przy rozwiniętej skorupie: ostatnia znana treść, 50 % krycia, bez akcji i pinezki.
  public static func gone(_ l: WidgetLine) -> WidgetLine {
    var x = l
    x.gone = true
    x.faded = true
    x.dimDot = true
    x.strong = false
    x.autoRing = false
    x.blink = false
    x.setGoal = false
    x.action = .none
    x.pin = .off
    x.row = nil
    return x
  }

  // MARK: linie agentów

  struct Built {
    var byId: [String: WidgetLine] = [:]
    /// Kandydaci do linii listy w kolejności rysowania.
    var candidates: [WidgetLine] = []
    /// Tryb kart: ilu pierwszych kandydatów to czekający na człowieka i wiersz pochodzenia (zawsze pierwsi na liście).
    var head = 0
    /// Tryb kart: kandydaci za `head` w kolejności WYBORU (pracujący, śledzeni wprost, reszta; w grupie kolejność kart).
    /// nil poza trybem kart: tam kolejność rysowania jest kolejnością wyboru.
    var pick: [WidgetLine]?

    /// Pierwsze `k` miejsc listy. Poza trybem kart i przy kandydatach mieszczących się w `k` = `candidates.prefix(k)`.
    /// W trybie kart o wejściu decyduje `pick`, a wybrani stoją w kolejności kart (lista odpowiada kartom wtyczki).
    func chosen(_ k: Int) -> [WidgetLine] {
      guard let pick, candidates.count > k, k > head else { return Array(candidates.prefix(k)) }
      let ids = Set(pick.prefix(k - head).map(\.id))
      return Array(candidates.prefix(head)) + candidates.dropFirst(head).filter { ids.contains($0.id) }
    }
    /// `mine.visible ∪ mine.others` bez filtra i bez schowanych gestem — do `N`.
    var universe: [String] = []
    /// Widoczni bieżącego filtra (posortowani) i Recent bieżącego filtra.
    var visible: [WidgetLine] = []
    var recent: [WidgetLine] = []
    var filterName: String?
    var tidyable = 0
  }

  static func agentLines(model m: WidgetModel, interaction i: WidgetInteraction, follow: WidgetFollowState?,
                         r3: WidgetR3Context) -> Built {
    var out = Built()
    guard let mn = m.mine else { return out }
    let fol = follow ?? m.follow
    func pin(_ id: String) -> WidgetPin {
      if let f = fol { return WidgetPin(pinned: f.contains(id), bell: false) }
      return i.pinOverrides[id] ?? mn.pin(id)
    }
    let flt = m.filter.flatMap { f in f.projectId == r3.filterProject ? f : nil }
    out.filterName = flt.map { $0.label.isEmpty ? "Project" : $0.label }
    let gone = i.dismissed.filter { !pin($0).pinned }
    let staleIds = Set(mn.stale)
    let unseen = Set(mn.unseen)
    let unseenEnds = Set((m.workflowEnds ?? []).filter { !$0.seen }.map(\.rowId))
    let saNotes = r3.superagent.map(SuperagentLineState.agentNotes) ?? [:]
    let autoIds = Set((r3.superagent?.agents ?? []).filter(\.driving).map(\.id))
    let visibleIds = mn.visible
    let othersIds = mn.others.filter { !visibleIds.contains($0) }
    let order = Dictionary((visibleIds + othersIds).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    // Dwie sesje spoza wtyczki w tym samym miejscu: do etykiety dochodzi skrócony tytuł (także w karcie pytania).
    let named = (visibleIds + othersIds).compactMap { m.rows[$0] }
    let names = WidgetList.distinctNames(named)
    // Wiersz czekający na człowieka: nazwa w dawnym limicie, żeby pytanie i zgoda nie oddawały miejsca nazwie.
    let waitNames = WidgetList.distinctNames(named, limit: WidgetLineText.nameMax)

    func make(_ id: String, other: Bool) -> WidgetLine? {
      guard let a = m.rows[id] else { return nil }
      var r = WidgetList.row(a, pin: pin(id), now: m.daemonNow, send: i.sends[id], other: other)
      let waits = r.state.waits
      if let n = (waits ? waitNames : names)[id] { r.name = n }
      r.stale = staleIds.contains(id)
      r.canDismiss = mn.tidy && !r.pinned && r.state != .working
      if fol != nil {
        r.follow = true
        if !r.pinned, let via = a.followedVia, let f = fol, f.contains(via) {
          r.via = f.item(via)?.name ?? m.groups?.group(via)?.name ?? ""
        }
      }
      let entered = i.enteredDone.contains(WidgetInteraction.doneKey(a))
      let endUnseen = unseenEnds.contains(id) && !entered
      let unseenDone = r.state == .done && !entered && (endUnseen || (mn.unseenKnown ? unseen.contains(id) : true))
      let note = saNotes[id]
      // Nazwa z etykietą i tytułem (`distinctNames`) ma własny, dłuższy limit; poza wierszem czekającym na człowieka.
      let nameMax = names[id] != nil && !waits ? WidgetList.labeledNameMax : WidgetLineText.nameMax
      var l = WidgetLine(id: id, kind: .agent, agentId: id, name: WidgetLineText.name(r.displayName, max: nameMax), hue: r.hue,
                         sentence: lineSentence(a, r))
      l.row = r
      // Kropka agenta, który skończył, zostaje zielona (także po obejrzeniu); przygasa tylko bezczynny.
      l.dimDot = r.state == .idle
      l.autoRing = autoIds.contains(id)
      l.strong = r.state.waits && r.state != .failed
      l.corner = r.corner
      l.faded = r.stale
      l.rank = WidgetLineUrgency.rank(r, unseenDone: unseenDone, autoAttention: note != nil)
      switch r.card {
      // Pytanie z opcjami rozkłada się zawsze (także kilka naraz i pytanie oddane do terminala: do przeczytania).
      case let .question(q): l.action = q.steps <= 1 || q.inTerminal ? .open(id) : .terminal(id)
      case let .permission(p):
        // WIDGET-R4: zwinięta zgoda słowami (opis z wywołania narzędzia); surowa komenda dopiero po rozłożeniu.
        l.action = .open(id)
        l.sentence = WidgetPermissionText.collapsed(p)
      default: l.action = .terminal(id)
      }
      // WIDGET-R4: element stanu zamiast gołego tekstu.
      switch r.state {
      case .question, .permission, .waiting, .failed:
        l.allowTall = true
      case .working:
        if case let .working(_, frac, label) = r.card, let lb = label, let f = frac {
          let wf = WidgetModel.focusWorkflow(a, now: m.daemonNow)
          l.progress = WidgetLineProgress(label: lb, fraction: f, name: wf.map { WidgetLineText.name($0.name) },
                                          phases: wf?.currentPhase != nil)
          l.corner = a.elapsedMs.map(WidgetShortClock.text)
        }
      case .done:
        l.glyph = .check
        // Róg jak w pozostałych stanach: czas od ostatniej zmiany stanu.
        if let now = m.daemonNow, let at = a.lastActive { l.corner = WidgetShortClock.text(ms: max(0, now - at)) }
        l.allowTall = unseenDone
        // Zdanie końca w `value` także po obejrzeniu; obejrzany różni się tylko miejscem w kolejności.
      case .idle:
        break
      }
      if endUnseen, let e = m.workflowEnds?.first(where: { $0.rowId == id && !$0.seen }) {
        l.sentence = WidgetWorkflowEnds.sentence(e)
        l.glyph = e.failed ? .cross : .check
        l.allowTall = true
        l.progress = nil
      }
      // kilka przebiegów. Najświeższy na mini-pasku z „×N”; śledzony wprost dostaje stos pod nazwą
      // w kolejności startu, jak odcinki w pasie.
      if let st = WidgetWorkflowStack.stack(a, ends: m.workflowEnds), !endUnseen || fol?.contains(id) == true {
        if let top = WidgetWorkflowStack.freshest(st), let lb = top.label {
          l.progress = WidgetLineProgress(label: lb, fraction: top.fraction, times: st.count,
                                          name: WidgetLineText.name(top.shortName))
          l.corner = a.elapsedMs.map(WidgetShortClock.text)
        } else if l.progress != nil {
          l.progress?.times = st.count
        }
        if fol?.contains(id) == true {
          l.stack = st.map { x in var y = x; y.clock = WidgetWorkflowStack.clock(x, now: m.daemonNow); return y }
          l.stackRows = stackRows(st.count)
          if endUnseen { l.sentence = lineSentence(a, r); l.glyph = r.state == .done ? .check : nil }
          l.allowTall = false
        }
      }
      if let n = note {
        l.sentence = n.text
        l.setGoal = n.setGoal
        l.strong = true
        l.hue = .amber
      }
      l.origin = r3.trails[id]
      if let n = r3.note, n.agentId == id {
        l.sentence = n.text
        l.dimSentence = true
        l.strong = false
      }
      switch pin(id).pinned {
      case true: l.pin = .on
      case false: l.pin = r.via.map { .via($0) } ?? .off
      }
      if note != nil || r3.note?.agentId == id { l.progress = nil; l.glyph = nil }
      l.full = l.sentence
      return shape(l)
    }

    var lines: [String: WidgetLine] = [:]
    for id in visibleIds where !gone.contains(id) { if let l = make(id, other: false) { lines[id] = l } }
    for id in othersIds where !gone.contains(id) { if let l = make(id, other: true) { lines[id] = l } }
    out.byId = lines
    out.universe = (visibleIds + othersIds).filter { lines[$0] != nil }

    let followedDirect: (String) -> Bool = { id in fol?.contains(id) ?? pin(id).pinned }
    let lastActive: (String) -> Double? = { m.rows[$0]?.lastActive }
    func sort(_ ls: [WidgetLine]) -> [WidgetLine] {
      WidgetLineUrgency.sorted(ls, lastActive: lastActive, followed: followedDirect, order: { order[$0] ?? Int.max })
    }
    let fVisible = (flt?.visible ?? visibleIds).filter { lines[$0] != nil }
    let fOthers = (flt?.others ?? othersIds).filter { lines[$0] != nil && !fVisible.contains($0) }
    // Ukryty („Hide”) nie wchodzi do widocznych żadną drogą: zostaje w „Others”, także czekający.
    let hid = r3.hiddenAgents
    var cand = fVisible.filter { !hid.contains($0) }
    for id in mn.othersWaiting where lines[id] != nil && !cand.contains(id) && !hid.contains(id) { cand.append(id) }
    if flt != nil {
      for id in out.universe where !cand.contains(id) && !hid.contains(id) && (lines[id]?.rank ?? 5) <= 1 { cand.append(id) }
    }
    // Agent z wierszem pochodzenia zawsze wchodzi do widocznych: zaraz po tych, którzy czekają na Ciebie.
    for id in out.universe where lines[id]?.origin != nil && !cand.contains(id) && !hid.contains(id) { cand.append(id) }
    let ranked = sort(cand.compactMap { lines[$0] })
    // Tryb kart (karty wtyczki z agentem, `cardOrder`): poza czekającymi na człowieka i wierszem pochodzenia lista idzie
    // w kolejności kart z usługi, nie pilności.
    let cardMode = visibleIds.contains { m.rows[$0]?.cardOrder != nil }
    // Agent w śledzonej grupie (przypięty tab albo projekt): przy wyborze miejsc w trybie kart liczy się jak śledzony
    // wprost, więc nie schodzi pod „Others” przed nieśledzonymi.
    func followedGroup(_ id: String) -> Bool {
      guard cardMode, let via = m.rows[id]?.followedVia, let f = fol else { return false }
      return f.contains(via)
    }
    // Kolejność listy: czekający na człowieka (pytanie, zgoda, błąd), agent z wierszem pochodzenia, pracujący,
    // śledzeni wprost (w trybie kart także przez grupę), reszta; w każdej grupie kolejność pilności.
    func pickTier(_ l: WidgetLine) -> Int {
      if l.rank <= 1 { return 0 }
      if l.origin != nil { return 1 }
      if l.rank == 3 { return 2 }
      let id = l.agentId ?? l.id
      return followedDirect(id) || followedGroup(id) ? 3 : 4
    }
    // W trybie kart grupy 2–4 rysują się razem w kolejności kart; o tym, kto się mieści, decyduje `pickTier` (`chosen`).
    func tier(_ l: WidgetLine) -> Int {
      let t = pickTier(l)
      return cardMode && t >= 2 ? 4 : t
    }
    func inOrder(_ ls: [WidgetLine]) -> [WidgetLine] {
      ls.enumerated().sorted { l, r in
        let a = order[l.element.agentId ?? l.element.id] ?? Int.max, b = order[r.element.agentId ?? r.element.id] ?? Int.max
        return a != b ? a < b : l.offset < r.offset
      }.map(\.element)
    }
    out.candidates = (0...4).flatMap { t in
      let ls = ranked.filter { tier($0) == t }
      return cardMode && t == 4 ? inOrder(ls) : ls
    }
    if cardMode {
      out.head = out.candidates.filter { tier($0) < 2 }.count
      let tail = Array(out.candidates.dropFirst(out.head))
      out.pick = (2...4).flatMap { t in tail.filter { pickTier($0) == t } }
    }
    out.visible = cardMode ? inOrder(fVisible.compactMap { lines[$0] }) : sort(fVisible.compactMap { lines[$0] })
    out.recent = fOthers.compactMap { lines[$0] }
    if mn.tidy {
      let local = gone.filter { id in out.universe.contains(id) || (visibleIds + othersIds).contains(id) }
        .filter { ["done", "idle"].contains(m.rows[$0]?.group ?? "") }
      out.tidyable = max(0, (flt?.tidyable ?? mn.tidyable) - local.count)
    }
    return out
  }

  /// Zdanie linii: jedno zdanie statusu, nie surowa wiadomość. Czekający i błąd: najpierw słowa sędziego
  /// (pytanie, potem „now”), bez nich ostatnie pytanie z wiadomości; reszta: pierwsze zdanie statusu.
  static func lineSentence(_ a: WidgetAgent, _ r: WidgetListRow) -> String {
    func word(_ s: String?) -> String? {
      guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
      return t
    }
    // WIDGET-R4: pełne zdanie (dopasowanie do jednego albo dwóch wierszy robi `shape`).
    let full = WidgetLineText.fullMax
    if a.waitsInCodex { return codexSentence(a, r, max: full) }
    switch r.state {
    case .question:
      return WidgetLineText.sentence(r.status, preferQuestion: true, max: full)
    case .waiting, .failed:
      let src = word(a.report?.question) ?? word(a.report?.now) ?? r.status
      return WidgetLineText.sentence(src, preferQuestion: r.state == .waiting, max: full)
    case .working:
      // Jedno krótkie zdanie o tym, co robi: sędzia, bieżące zadanie, a surowa linia narzędzia → czasownik.
      if let n = word(a.report?.now) { return WidgetLineText.sentence(n, max: full) }
      if let t = word(a.tasks?.current) { return WidgetLineText.sentence(t, max: full) }
      if let d = word(a.detailText) { return WidgetToolPhrase.phrase(d) ?? WidgetLineText.sentence(d, max: full) }
      return "Working"
    case .done:
      if let d = word(WidgetModel.statusLine(a)), WidgetToolPhrase.phrase(d) != nil { return WidgetLines.finishedText }
      return WidgetLineText.sentence(r.status, max: full)
    default:
      return WidgetLineText.sentence(r.status, max: full)
    }
  }

  /// Wskazówka na początku wiersza Codexa, który czeka (Codex nie przyjmuje odpowiedzi z widgetu). Wskazówka nigdy
  /// nie jest ucinana: skrót dotyczy tylko treści po niej („answer in Codex · allow Bash?”).
  public static let codexHint = "answer in Codex"

  static func codexSentence(_ a: WidgetAgent, _ r: WidgetListRow, max full: Int) -> String {
    let raw = [a.report?.question, a.detailText, r.status]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
    // Zdanie usługi już mówi, gdzie odpowiedzieć („answer in Codex”, „check in Codex · pending download”).
    if raw.lowercased().hasPrefix(codexHint.lowercased()) || raw.lowercased().hasPrefix("check in codex") { return raw }
    // Pusta treść albo ogólne „needs your input” nic nie dodaje do wskazówki.
    if raw.isEmpty || raw == "needs your input" { return codexHint }
    let rest = WidgetLineText.sentence(raw, preferQuestion: true, max: Swift.max(12, full - codexHint.count - 3))
    return "\(codexHint) · \(rest)"
  }

  // MARK: „More”

  static func moreView(model m: WidgetModel, interaction i: WidgetInteraction, lines all: Built, r3: WidgetR3Context,
                       bodyMax: CGFloat) -> (view: WidgetMoreView, height: CGFloat) {
    // Słowa filtrów w wierszu tytułu, między „this Mac” a licznikiem.
    let chips = WidgetChips.make(model: m, active: r3.filterProject,
                                 width: r3.listWidth - WidgetListTitle.reserved(total: all.universe.count), words: true)
    var rows = all.visible, recent = all.recent
    if let held = i.freeze.moreRows {
      // Widok otwarty: zamrożona kolejność obu sekcji (zniknięci wyszarzeni); nowy agent dopisuje się na końcu swojej
      // sekcji, więc nic nad nim się nie rusza.
      let heldRecent = i.freeze.moreRecent ?? []
      let heldIds = Set((held + heldRecent).map(\.id))
      rows = held.map { all.byId[$0.id] ?? gone($0) } + all.visible.filter { !heldIds.contains($0.id) }
      recent = heldRecent.map { all.byId[$0.id] ?? gone($0) } + all.recent.filter { !heldIds.contains($0.id) }
    }
    // WIDGET-R4: w „More” każda linia ma jeden wiersz (lista się przewija; wysokość wiersza stała 26 pt).
    // Wysokość wiersza stała, więc bez wiersza pochodzenia (ślad niesie pas i lista w trzech wierszach).
    rows = rows.map { var x = shape($0, forced: false); x.origin = nil; x.listRow = true; return x }
    recent = recent.map { var x = shape($0, forced: false); x.origin = nil; x.listRow = true; return x }
    let geo = WidgetLineLayout.moreHeight(visible: rows.count, recent: recent.count, keys: r3.listFocus && r3.keyHints,
                                          bodyMax: bodyMax)
    let v = WidgetMoreView(chips: chips, rows: rows, recent: recent, tidyable: all.tidyable, scrolls: geo.scrolls)
    return (v, geo.height)
  }

  // MARK: pytanie aplikacji

  /// Id wiersza karty pytania aplikacji (nie koliduje z id agentów; bez lease widza, bo stan wiersza to `waiting`).
  public static let appAskRowId = "app-ask"

  /// Treść skorupy z kartą pytania aplikacji: rozłożona linia w miejscu listy, w wierszu agenta wołającego albo
  /// samodzielnie z nazwą „modularOS”. Wysokość z `R2CardLayout.geometry`, nie wyżej niż `bodyMax`.
  public static func appAskBody(_ ask: AppAsk, face: AppAskFace, r3: WidgetR3Context, keepOpen: Bool) -> WidgetLinesBody {
    let bodyMax = WidgetLineLayout.bodyMax(band: r3.bandHeight, ceiling: r3.ceiling)
    var line = WidgetLine(id: appAskRowId, kind: .agent, agentId: face.agentId, name: face.name, hue: face.hue,
                          sentence: AppAskFace.stateWord)
    line.action = .none
    let row = WidgetListRow(id: appAskRowId, name: face.name, state: .waiting, status: AppAskFace.stateWord,
                            corner: face.expires, card: .waiting(AppAskFace.stateWord))
    line.row = row
    let content = WidgetOpenLine.Content.appAsk(ask)
    let chrome = WidgetLineLayout.cardPadTop + WidgetLineLayout.cardPadBottom
    let r = R2CardLayout.appAskGeometry(face, listWidth: r3.listWidth)
    let h = min(bodyMax, chrome + r.card.card)
    let g = WidgetOpenGeometry(height: h, questionLines: 0, questionGap: R2CardLayout.gap,
                               padBottom: WidgetLineLayout.cardPadBottom, optionsScroll: false)
    var o = WidgetOpenLine(line: line, row: row, content: content, geometry: g, commandLines: 0, height: h)
    o.card = r.card
    o.ask = face
    var b = WidgetLinesBody(mode: .open(appAskRowId))
    b.keepOpen = keepOpen
    b.open = o
    b.height = h
    return b
  }

  // MARK: otwarta linia

  /// Karta w liście: bez marginesów karty rozłożonej i bez linii klawiszy; `room` = miejsce na całą kartę.
  static func cardLine(_ line: WidgetLine, row: WidgetListRow, r3: WidgetR3Context, room: CGFloat) -> WidgetOpenLine? {
    let content: WidgetOpenLine.Content
    switch row.card {
    case let .question(q): content = .question(q)
    case let .permission(p): content = .permission(p)
    default: return nil
    }
    let r = R2CardLayout.geometry(content, row: row, listWidth: r3.listWidth, cellWidth: r3.cellWidth,
                                  measure: r3.measure(row), full: r3.showMore.contains(row.id), dictation: r3.dictation,
                                  room: room)
    let g = WidgetOpenGeometry(height: r.card.card, questionLines: r.card.questionLines, questionGap: R2CardLayout.gap,
                               padBottom: 0, optionsScroll: r.card.scrolls)
    var o = WidgetOpenLine(line: line, row: row, content: content, geometry: g, commandLines: r.card.commandLines,
                           height: r.card.card, command: r.command)
    o.card = r.card
    return o
  }

  static func openLine(_ line: WidgetLine, row: WidgetListRow, r3: WidgetR3Context, bodyMax: CGFloat) -> WidgetOpenLine? {
    let content: WidgetOpenLine.Content
    switch row.card {
    case let .question(q): content = .question(q)
    case let .permission(p): content = .permission(p)
    default: return nil
    }
    let keys = r3.keyHints ? WidgetLineLayout.keysBlock : 0
    let chrome = WidgetLineLayout.cardPadTop + WidgetLineLayout.cardPadBottom + keys
    let r = R2CardLayout.geometry(content, row: row, listWidth: r3.listWidth, cellWidth: r3.cellWidth,
                                  measure: r3.measure(row), full: r3.showMore.contains(row.id), dictation: r3.dictation,
                                  room: bodyMax - chrome)
    let h = min(bodyMax, chrome + r.card.card)
    let g = WidgetOpenGeometry(height: h, questionLines: r.card.questionLines, questionGap: R2CardLayout.gap,
                               padBottom: WidgetLineLayout.cardPadBottom, optionsScroll: r.card.scrolls)
    var o = WidgetOpenLine(line: line, row: row, content: content, geometry: g, commandLines: r.card.commandLines,
                           height: h, command: r.command)
    o.card = r.card
    return o
  }

  /// Karta w języku powierzchni sprzed R2 (krój maszynowy, linia klawiszy): zostaje jako wzór geometrii.
  static func surfaceOpenLine(_ line: WidgetLine, row: WidgetListRow, r3: WidgetR3Context, bodyMax: CGFloat) -> WidgetOpenLine? {
    switch row.card {
    case let .question(q):
      // Pytanie za kolumną znaku krojem mono 12 pt: tyle znaków w wierszu co polecenie.
      let ql = r3.openQuestionLines
        ?? WidgetLineLayout.estimateLines(q.text, perLine: WidgetOpenCard.commandChars(listWidth: r3.listWidth, cellWidth: r3.cellWidth),
                                          max: WidgetLineLayout.maxQuestionLines)
      let g = q.inTerminal
        ? WidgetLineLayout.terminalQuestion(questionLines: ql, options: q.options.count, bodyMax: bodyMax)
        : WidgetLineLayout.question(questionLines: ql, options: q.options.count, bodyMax: bodyMax)
      return WidgetOpenLine(line: line, row: row, content: .question(q), geometry: g, commandLines: 0, height: g.height)
    case let .permission(p):
      // Wiersze polecenia liczone tu w kolumnach kroju mono: karta rysuje dokładnie te wiersze. Bez Allow (zgoda
      // Codexa dla polecenia uciętego przez usługę) pole niesie jedno zdanie zamiast polecenia: jedna linia.
      let cmd = WidgetOpenCard.command(p, listWidth: r3.listWidth, cellWidth: r3.cellWidth)
      let c = !p.allowable ? 1 : min(WidgetLineLayout.maxCommandLines, max(1, cmd.lines.count))
      let h = min(bodyMax, WidgetLineLayout.permissionHeight(commandLines: c))
      let g = WidgetOpenGeometry(height: h, questionLines: 0, questionGap: 0, padBottom: WidgetLineLayout.listPadBottom,
                                 optionsScroll: false)
      return WidgetOpenLine(line: line, row: row, content: .permission(p), geometry: g, commandLines: c, height: h,
                            command: cmd)
    default:
      return nil
    }
  }

  // MARK: linie samoczynne

  /// Linia końca workflowu: nazwa workflowu, „Finished 14:33 · 4/4 phases · 11/11 agents”.
  /// gdy agent `row` ma jeszcze inny biegnący przebieg — nazwa agenta i „review finished 3/3”.
  public static func endLine(_ e: WidgetWorkflowEnd, row: WidgetAgent? = nil, timeZone: TimeZone = .current) -> WidgetLine {
    let several = WidgetWorkflowStack.endSentence(e, row: row)
    let name = several != nil ? (row?.name ?? "") : e.name
    var l = WidgetLine(id: "end:\(e.id)", kind: .end, agentId: e.rowId,
                       name: name.isEmpty ? "Workflow" : WidgetLineText.name(name), hue: e.hue,
                       sentence: several ?? WidgetWorkflowEnds.sentence(e, timeZone: timeZone))
    l.action = .terminal(e.rowId)
    l.rank = e.failed ? 1 : 2
    l.glyph = e.failed ? .cross : .check
    l.allowTall = true
    l.full = l.sentence
    return shape(l)
  }

  /// WIDGET-R4: dopasowanie zdania do linii — jeden albo dwa wiersze (`WidgetLineFit`), cięcie na granicy słowa.
  /// `forced` = wysokość zamrożona (rozwinięta skorupa); linia z mini-paskiem postępu zostaje jednowierszowa.
  public static func shape(_ l: WidgetLine, forced: Bool? = nil) -> WidgetLine {
    var x = l
    // linia ze stosem ma jeden wiersz nazwy i zdania (stos rośnie pod nią).
    if x.stackRows > 0 {
      let f = WidgetLineFit.fit(name: x.name, sentence: x.progress?.text ?? x.full ?? x.sentence,
                                glyph: x.progress == nil && x.glyph != nil, allowTall: false, forced: false)
      x.sentence = f.sentence
      x.tall = false
      return x
    }
    guard x.kind != .back else {
      x.tall = forced ?? false
      return x
    }
    // Workflow i zadania: faza jako tekst w zdaniu, jeden wiersz.
    if let p = x.progress {
      let f = WidgetLineFit.fit(name: x.name, sentence: p.text, allowTall: false, forced: false)
      x.sentence = f.sentence
      x.tall = forced ?? false
      return x
    }
    let f = WidgetLineFit.fit(name: x.name, sentence: x.full ?? x.sentence, glyph: x.glyph != nil,
                              allowTall: x.allowTall, forced: forced)
    x.sentence = f.sentence
    x.tall = f.tall
    return x
  }

  public static let listeningText = "Listening…"

  /// WIDGET-R4: linia „Listening…” przy rozmowie z Glauką z przycisku; z transkrypcją na żywo — ostatnie słowa (koniec
  /// tekstu, bo tam przybywa), przycięte od początku na granicy słowa.
  public static func listeningLine(_ heard: String) -> WidgetLine {
    let t = WidgetLineText.flatten(heard)
    var s = listeningText
    if !t.isEmpty {
      s = "Listening:"
      let room = WidgetLineFit.charsPerLine - "Glauka".count - WidgetLineFit.nameGap - s.count - 1
      var tail = t
      if tail.count > room {
        tail = String(tail.suffix(room - 1))
        if let sp = tail.firstIndex(of: " ") { tail = String(tail[tail.index(after: sp)...]) }
        tail = "…" + tail
      }
      s += " " + tail
    }
    var l = WidgetLine(id: "glauka-listening", kind: .note, name: "Glauka", hue: .cu, sentence: s)
    l.strong = true
    l.action = .none
    return l
  }

  /// Linia powrotu: „While away” + liczniki z kropkami; klik = lista.
  public static func backLine(_ a: WidgetAwayState?, awayId: String) -> WidgetLine {
    var l = WidgetLine(id: "back:\(awayId)", kind: .back, name: WidgetAway.lineTitle, hue: .dim)
    l.counts = a.map(WidgetAway.counts) ?? []
    l.action = .lines
    return l
  }

  /// Notka jako linia samoczynna: z nazwą agenta (gdy jest) albo szara bez nazwy.
  static func noteLine(_ text: String, agentId: String?, lines: [String: WidgetLine], model m: WidgetModel) -> WidgetLine {
    guard let id = agentId, let base = lines[id] ?? m.rows[id].map({ a in
      WidgetLine(id: id, kind: .agent, agentId: id, name: a.name.isEmpty ? "Agent" : WidgetLineText.name(a.name),
                 hue: WidgetList.state(a).hue)
    }) else {
      var l = WidgetLine.note(text)
      l.action = .lines
      return l
    }
    var l = base
    l.sentence = text
    l.full = text
    l.glyph = nil
    l.progress = nil
    l.allowTall = false
    l.tall = false
    l.dimSentence = false
    l.strong = false
    l.command = nil
    l.corner = nil
    l.setGoal = false
    l.action = .lines
    return shape(l)
  }
}

public extension WidgetViewState {
  /// Karta pytania aplikacji w miejscu treści linii (tylko przy rozwiniętej skorupie kierunku A; skorupę trzyma
  /// kontroler, dopóki karta stoi). Pas, skrzydła i pole „+” bez zmian.
  func withAppAsk(_ lines: WidgetLinesBody?) -> WidgetViewState {
    guard let lines, var b = body else { return self }
    var s = self
    b.kind = .lines
    b.lines = lines
    s.body = b
    return s
  }
}
