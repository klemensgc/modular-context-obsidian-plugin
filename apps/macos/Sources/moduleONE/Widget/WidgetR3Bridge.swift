// R3 (kontrakt R3 §2.2): jedyny punkt styku torów W1 (pas, skrzydła, linie) i W2 (Glauka-pet, kapsuła,
// superagent). Kierunek A (WP-MINIMAL-A §4.9, §7, §8): W2 oddaje stan superagenta (W1 rysuje z niego jedną linię),
// akcje tej linii, notkę superagenta, stan auto wiersza (pozycja „Auto” w menu prawego kliku), przywołanie Glauki
// („Talk to Glauka”) i to, czy rozmowa jest otwarta; W1 oddaje skrzydło śledzonych z dołem bieżącej skorupy (sowa
// z kapsułą zjeżdża pod linię samoczynną). Wątek główny.
import AppKit
import MOCore
import SwiftUI

/// Co zajmuje lewe skrzydło w pełnym rozmiarze (S2).
enum WidgetLeftOccupant: String, Equatable { case workflowEnd, focus, workflow, pinned, empty }

/// Strona śledzonych w punktach ekranu (W1 → W2): pet siada przy niej, chowa się przy `focusActive`. FOLLOW §5.1: przy
/// „Dots · Following” leży po prawej (`onRight`), a pet idzie za nią. `shellBottom` = dolna krawędź bieżącej skorupy
/// (y ekranu): przy rozmowie i linii samoczynnej sowa z kapsułą stoi pod nią (§8.4).
struct WidgetLeftWingInfo: Equatable {
  var frame: CGRect = .zero
  var occupant: WidgetLeftOccupant = .empty
  var focusActive = false
  var onRight = false
  var shellBottom: CGFloat?
}

/// Niebieska obwódka „tu działa auto” na kropce taba; `fireAt` = odliczanie (obwódka się kurczy), ms epoch demona.
struct WidgetAutoRing: Equatable { var fireAt: Double?; var startedAt: Double? }

/// Akcje linii superagenta (W2 wykonuje trasy `/api/superagent/*`).
struct SuperagentLineActions {
  var stop: () -> Void = {}
  var cancel: (_ decisionId: String) -> Void = { _ in }
  var send: (_ decisionId: String) -> Void = { _ in }
  var extend: (_ agentId: String) -> Void = { _ in }
  var setGoal: (_ agentId: String, _ name: String) -> Void = { _, _ in }
  var showLog: () -> Void = {}
}

/// Pozycja „Auto” w menu wiersza: dostępna (wiersz `p:` z sesją, demon ma superagenta) i stan.
struct WidgetAutoState: Equatable {
  var available: Bool
  var on: Bool
}

final class WidgetR3Bridge: ObservableObject {
  static let shared = WidgetR3Bridge()
  // W1 → W2
  /// W1 woła po każdym udanym odczycie `GET /api/agents?monitor=1` (surowe bajty odpowiedzi).
  var onSnapshotData: ((Data) -> Void)?
  @Published var leftWing = WidgetLeftWingInfo()
  // W2 → W1
  /// tabId → obwódka auto.
  @Published var autoRings: [String: WidgetAutoRing] = [:]
  /// Pet G1 działa: W1 chowa śpiącą mini-Glaukę w lewym skrzydle.
  @Published var petActive = false
  /// Licznik wczytań sowy z arkusza Glauki (`GlaukaAdvisorLook.setOwl`): widoki z jej twarzą przerysowują się po nim.
  @Published var owlRevision = 0
  /// Pole `superagent` ostatniej migawki (nil = stary demon); W1 buduje z niego linię superagenta.
  @Published var superagent: SuperagentView?
  /// Etap 3: agent, który odpowiada innym (`mpRuns` z `/api/agents`): wiersze z „Stop” na liście.
  @Published var mpRuns: [MPRunLine] = []
  /// Notka linii superagenta po akcji albo z `notice` (4 s).
  @Published var superNote: String?
  /// Nowa notka superagenta (`notice.id`) — w spoczynku linia samoczynna priorytetu 5.
  @Published var superNotice: SuperagentNotice?
  /// Rozmowa z Glauką otwarta (kapsuła na ekranie): najechanie nie rozwija linii (§8.4).
  @Published var conversationOpen = false
  var superActions = SuperagentLineActions()
  /// Stan auto wiersza i przełączenie (menu prawego kliku); nil = demon bez superagenta.
  var autoFor: ((String) -> WidgetAutoState)?
  var toggleAuto: ((String) -> Void)?
  /// „Talk to Glauka” (menu prawego kliku pasa): sowa się wysuwa i od razu otwiera kapsułę.
  var talk: (() -> Void)?
  /// WIDGET-R4: przycisk Glauki w widgecie — ta sama rozmowa w trybie głosu: pierwszy klik zaczyna nagranie (fala
  /// kapsuły), drugi kończy i wysyła. Nil = Glauka niedostępna (pet nie wpięty).
  var talkVoice: (() -> Void)?
  /// W2 → W1: rozmowa nagrywa głos (nil = nie); tekst = transkrypcja na żywo („” = jeszcze nic).
  @Published var glaukaListening: String?
  // F2-APP (autopilot etap 1, projekt §3): sowa schowana do pasa = mała głowa na lewym końcu pasa (W1 rysuje śpiącą
  // Glaukę, gdy `petActive` jest fałszem), bursztynowa kropka przy niej, gdy coś czeka; klik w głowę = powrót.
  /// W2 → W1: sowa schowana do pasa przez właściciela.
  @Published var glaukaHidden = false
  /// W2 → W1: schowana, a coś na właściciela czeka (bursztynowa kropka przy głowie).
  @Published var glaukaPending = false
  /// W2 → W1: sowa przeciągana nad wcięciem — głowa w pasie podświetla cel upuszczenia.
  @Published var glaukaDropTarget = false
  /// W1 → W2: klik w głowę w pasie / „Show Glauka” w pasku stanu.
  var showGlauka: (() -> Void)?
  /// „Hide Glauka” w pasku stanu.
  var hideGlauka: (() -> Void)?
  // F3-APP (autopilot etap 1, projekt §2 stany 1b–9): pętla ⌥V. Stan karty szkicu i linii „patrzy i słucha” trzyma
  // sterownik Glauki (W2) w `glaukaCard`; W1 rysuje go pod skorupą (`GlaukaCardPanel`) i mówi, gdzie stoi skorupa.
  /// W2 → W1: stan karty (jeden obiekt na proces; pisze wyłącznie sterownik Glauki).
  let glaukaCard = GlaukaCardStore()
  var glaukaCardActions = GlaukaCardActions()
  /// W2 → W1: coś z pętli ⌥V wisi pod wcięciem (linia, karta, odłożony szkic, zdanie).
  @Published var glaukaCardVisible = false
  /// W2 → W1: karta chce klawiatury (pole poprawki, Enter, ↑↓, ⌘C, Esc).
  @Published var glaukaCardKey = false
  /// W2 → W1: bez widgetu — gdzie stoi sowa (punkty ekranu), dymek z promptem przy niej.
  var glaukaAnchor: CGPoint?

  init() {}
}
