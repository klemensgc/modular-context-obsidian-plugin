// Widok widgetu (WP-DESKTOP DT-6; K0-76…K0-81): czarna skorupa z „uszami” przy wcięciu, pas z kropkami i — po
// rozwinięciu — treść (`ExpandedView`). Skorupę rysuje SwiftUI (a nie `NotchShellView`), żeby rozwinięcie i zwinięcie
// były jednym ruchem kształtu: panel ma już docelowy (większy) rozmiar, a skorupa rośnie do niego W DÓŁ — pas
// i górna krawędź stoją (ROZWIJANIE 16.11); przy zwijaniu panel zmniejsza się dopiero po animacji (`WidgetController`).
//
// Skorupa w spoczynku jest niesymetryczna, a okno panelu ma stałą szerokość wyśrodkowaną na wcięciu.
// Skorupa leży w oknie w `WidgetCanvas.shellX` i zmiana skrzydeł przesuwa jej krawędzie krótką sprężyną (ok. 0,25 s,
// `wingSpring`) bez ruszania okna; rozwinięcie i zwinięcie zostają przy `spring`.
//
// Klik w skorupę poza przyciskami (`actions.shellTap`) to klik maszyny stanów (przypnij / odepnij) — tylko w treści
// sprzed R2. Kierunek A (WP-MINIMAL-A): treść = `WidgetLinesView` (linie 26 pt, „More”, rozłożona linia, linia
// samoczynna), przewija się tylko lista w „More” i opcje pytania ponad sufit.
// Widok nie liczy niczego sam: dane z `WidgetViewState` (MOCore), wymiary z `WidgetCanvas`.
import AppKit
import MOCore
import SwiftUI

/// Akcje widoku (wątek główny). Domyślnie nic nie robią (zrzuty, podgląd).
struct WidgetActions {
  // Treść sprzed R2 (stary demon, `ExpandedView`).
  /// Klik w skorupę poza przyciskami → `WidgetEvent.click`.
  var shellTap: () -> Void = {}
  /// Klik w kropkę alarmu → ack.
  var ackAlarm: (_ key: String) -> Void = { _ in }
  /// „Answer”: agent i alarm do potwierdzenia (nil = linia „kto czeka”).
  var answer: (_ agentId: String, _ alarmKey: String?) -> Void = { _, _ in }
  /// „Show log”: agent i alarm do potwierdzenia.
  var showLog: (_ agentId: String, _ alarmKey: String?) -> Void = { _, _ in }
  var openBoard: () -> Void = {}
  var mic: () -> Void = {}
  /// „1 OF N” → następny alarm.
  var nextAlarm: () -> Void = {}

  // Pas (R2, R3, FOLLOW).
  /// Klik w pas poza elementami: terminal najpilniejszego (D3); stary demon = `shellTap`.
  var bandTap: () -> Void = {}
  /// Klik w lewe skrzydło: terminal przypiętego (D5).
  var leftWing: () -> Void = {}
  /// Klik w kropkę tabu / grupy.
  var focusTab: (_ tabId: String) -> Void = { _ in }
  /// Klik w głowę osoby, której pytanie czeka: okno Ustawień na ekranie pytania.
  var personAsk: (_ questionId: String) -> Void = { _ in }
  /// Klik w znak Twojego Maca: prawa powierzchnia tego Maca (lista albo podgląd, `MacSignCell.click`).
  var macSign: (_ cell: MacSignCell) -> Void = { _ in }
  /// Klik w `+N` za znakami: lista z rozwiniętym pierwszym ukrytym Makiem.
  var macMore: (_ firstHidden: String?) -> Void = { _ in }
  /// Klik w wiersz pochodzenia `From <Mac>` (Mac docelowy): karta sterowania tego zadania po prawej.
  var trail: (_ taskId: String) -> Void = { _ in }
  /// Klik w kropkę przegranego, znak końca (= terminal agenta workflowu) albo wiersz śledzonych.
  var leftTarget: (_ target: WidgetLeftTarget) -> Void = { _ in }
  /// Dwuklik w znak workflowu (albo „Dismiss” z menu): zdjęcie znaku z pasa.
  var dismissWorkflow: (_ sign: WidgetWorkflowSign) -> Void = { _ in }
  /// Klik w znak końca workflowu: pierwszy od razu terminal, drugi klik dwukliku (`clickCount` ≥ 2) zdejmuje znak.
  var endMarkClick: (_ endId: String, _ clickCount: Int) -> Void = { _, _ in }

  // Kierunek A (WP-MINIMAL-A).
  /// Klik w linię: terminal, rozłożenie albo lista (`WidgetLine.action`).
  var lineTap: (_ line: WidgetLine) -> Void = { _ in }
  /// Klik w nazwę w nagłówku rozłożonej linii: terminal agenta.
  var focus: (_ agentId: String) -> Void = { _ in }
  /// Klik w resztę nagłówka rozłożonej linii: z powrotem do linii.
  var openHeader: () -> Void = {}
  /// „Show more” pod pytaniem dłuższym niż trzy wiersze: pytanie w całości w tej samej karcie.
  var showMore: (_ agentId: String) -> Void = { _ in }
  /// Pinezka Follow pod kursorem (D5).
  var pin: (_ agentId: String) -> Void = { _ in }
  /// „Set goal” na linii agenta z auto bez celu.
  var setGoal: (_ agentId: String) -> Void = { _ in }
  /// „More · N” i „‹” w widoku „More”.
  var more: () -> Void = {}
  var back: () -> Void = {}
  /// Opcje pytania (indeksy od 0) i identyfikator decyzji.
  var answerOption: (_ agentId: String, _ options: [Int], _ requestId: String?) -> Void = { _, _, _ in }
  /// Wiersz głosu: dyktowanie odpowiedzi dla agenta.
  var answerVoice: (_ agentId: String, _ requestId: String?) -> Void = { _, _ in }
  var permission: (_ agentId: String, _ allow: Bool, _ requestId: String?) -> Void = { _, _, _ in }
  /// Ramki linii (układ `WidgetView.space`): najechanie i prawy klik.
  var rowFrames: (_ frames: [String: CGRect]) -> Void = { _ in }
  /// Ramki całych kart pytania albo zgody (id wiersza → ramka): tylko prawy klik w tło karty.
  var cardFrames: (_ frames: [String: CGRect]) -> Void = { _ in }
  /// „Clear finished” (`POST /api/tidy`).
  var tidy: () -> Void = {}
  /// Chip projektu (nil / „” = „All”), „+N” (menu z resztą projektów), ramki chipów.
  var selectChip: (_ projectId: String?) -> Void = { _ in }
  var moreChips: () -> Void = {}
  var chipFrames: (_ frames: [String: CGRect]) -> Void = { _ in }
  /// WIDGET-R4: przycisk Glauki (start / stop rozmowy głosem).
  var glauka: () -> Void = {}

  // „+” przy kropkach: nowy agent (`WidgetPlus`, MOCore). Agenta uruchamia wyłącznie `plusStart` (przycisk „Start”)
  // i `plusSubmit` (Enter w polu), gdy głównym przyciskiem jest „Start”; reszta nigdy.
  /// Klik w „+” w pasie: pole albo zamknięcie.
  var plus: () -> Void = {}
  /// Pole otwarte (znak „+” jaśniejszy).
  var plusOpen: () -> Bool = { false }
  var plusType: (_ text: String) -> Void = { _ in }
  /// Wybór folderu (`true`) albo narzędzia (`false`): zwykłe menu pod kursorem.
  var plusMenu: (_ folders: Bool) -> Void = { _ in }
  /// „Prepare” (pole wyboru zaznaczone): prośba do superagenta.
  var plusPrepare: () -> Void = {}
  /// Pole wyboru „Add context from my other agents” (klik w znacznik albo w napis).
  var plusAssist: () -> Void = {}
  /// Enter w polu: to samo co główny przycisk („Start” albo „Prepare”).
  var plusSubmit: () -> Void = {}
  var plusEdit: () -> Void = {}
  var plusShowMore: () -> Void = {}
  /// „Cancel” i Esc.
  var plusCancel: () -> Void = {}
  /// „Start” — jedyna akcja, która uruchamia agenta.
  var plusStart: () -> Void = {}
}

/// Przycisk Glauki na ekranie (WIDGET-R4): wariant i czy Glauka słucha (pulsujący pierścień).
struct WidgetGlaukaButtonState: Equatable {
  var variant: WidgetGlaukaButtonVariant
  var listening: Bool
}

/// Wymiary skorupy (pt). Zmiana jest animowana.
struct WidgetCanvas: Equatable {
  var shellWidth: CGFloat
  var shellHeight: CGFloat
  var bandHeight: CGFloat
  var radius: CGFloat
  var ear: CGFloat = 9
  /// Szerokość lewego i prawego skrzydła pasa (osobno, ANIM) i bok pasa.
  var leftWing: CGFloat = 0
  var rightWing: CGFloat = 0
  var bandPadding: CGFloat = 18
  /// Lewa krawędź korpusu skorupy w oknie panelu (pt). Domyślnie `ear`: okno = skorupa + uszy (zrzuty).
  var shellX: CGFloat = 9
  /// Jaki ruch ma zmiana: rozwinięcie/zwinięcie (`shell`) albo sama zmiana skrzydeł (`wing`, krótszy ruch).
  var motion: Motion = .shell
  /// Lewa krawędź lewego i prawego skrzydła w oknie panelu (pt), przyklejone do wcięcia (R2, D1: te same punkty
  /// ekranu w spoczynku i po rozwinięciu; `NotchGeometry.wingAnchors`). nil = przy bokach skorupy (zrzuty sprzed R2).
  var leftWingX: CGFloat?
  var rightWingX: CGFloat?

  enum Motion: Equatable { case shell, wing }
}

/// Kształt skorupy w polu `shell + 2 × ear`: prostokąt z zaokrąglonymi dolnymi rogami i wklęsłymi „uszami” u góry
/// (makieta `.fl/.fr`: ćwiartka koła o środku w dolnym zewnętrznym rogu kwadratu ucha). Układ y w dół.
struct NotchShellShape: Shape {
  var radius: CGFloat
  var ear: CGFloat

  var animatableData: CGFloat {
    get { radius }
    set { radius = newValue }
  }

  func path(in rect: CGRect) -> Path {
    var p = Path()
    let s = rect.insetBy(dx: ear, dy: 0)
    guard s.width > 0, s.height > 0 else { return p }
    let r = max(0, min(radius, s.width / 2, s.height))
    p.move(to: CGPoint(x: s.minX, y: s.minY))
    p.addLine(to: CGPoint(x: s.maxX, y: s.minY))
    p.addLine(to: CGPoint(x: s.maxX, y: s.maxY - r))
    p.addRelativeArc(center: CGPoint(x: s.maxX - r, y: s.maxY - r), radius: r, startAngle: .degrees(0),
                     delta: .degrees(90))
    p.addLine(to: CGPoint(x: s.minX + r, y: s.maxY))
    p.addRelativeArc(center: CGPoint(x: s.minX + r, y: s.maxY - r), radius: r, startAngle: .degrees(90),
                     delta: .degrees(90))
    p.closeSubpath()
    guard ear > 0, s.height >= ear else { return p }
    p.move(to: CGPoint(x: s.minX - ear, y: s.minY))
    p.addLine(to: CGPoint(x: s.minX, y: s.minY))
    p.addLine(to: CGPoint(x: s.minX, y: s.minY + ear))
    p.addRelativeArc(center: CGPoint(x: s.minX - ear, y: s.minY + ear), radius: ear, startAngle: .degrees(0),
                     delta: .degrees(-90))
    p.closeSubpath()
    p.move(to: CGPoint(x: s.maxX + ear, y: s.minY))
    p.addLine(to: CGPoint(x: s.maxX, y: s.minY))
    p.addLine(to: CGPoint(x: s.maxX, y: s.minY + ear))
    p.addRelativeArc(center: CGPoint(x: s.maxX + ear, y: s.minY + ear), radius: ear, startAngle: .degrees(180),
                     delta: .degrees(90))
    p.closeSubpath()
    return p
  }
}

/// Sam korpus skorupy (bez uszu): przycięcie treści i pole kliknięcia.
struct NotchBodyShape: Shape {
  var radius: CGFloat

  var animatableData: CGFloat {
    get { radius }
    set { radius = newValue }
  }

  func path(in rect: CGRect) -> Path {
    NotchShellShape(radius: radius, ear: 0).path(in: rect)
  }
}

struct WidgetView: View {
  let state: WidgetViewState
  let canvas: WidgetCanvas
  var micActive = false
  /// Zamiennik przycisku mikrofonu (tor głosu, DT-8).
  var micSlot: AnyView?
  /// Wiersz dyktowania w miejscu wiersza Glauki (tor głosu, DT-22).
  var dictation: AnyView?
  /// Animacje (pierścień bez miary, pulsowanie, sprężyna). Zrzuty: false.
  var animate = true
  var actions = WidgetActions()
  /// Wiersz głosu nagrywa dla tego agenta; częściowa transkrypcja albo notka mikrofonu.
  var voiceTarget: String?
  var voiceLine: String?
  /// R3: obwódki auto (mostek W2), przesunięcie zegara demona, duch przeciąganej kropki.
  var autoRings: [String: WidgetAutoRing] = [:]
  var daemonOffsetMs: Double = 0
  var ghost: WidgetGhost?
  /// Jak treść pojawia się pod pasem (ROZWIJANIE, przełącznik `widget.reveal.style`).
  var reveal: WidgetRevealStyle = .curtain
  /// WIDGET-R4: przycisk Glauki (nil = brak).
  var glauka: WidgetGlaukaButtonState?
  /// „+”: pole albo karta nowego agenta nad listą (nil = zamknięte).
  var plus: WidgetPlus?
  /// Miejsce na „+” w treści (`WidgetPlusStack.room`, liczy kontroler).
  var plusRoom: CGFloat = .greatestFiniteMagnitude

  /// Układ współrzędnych ramek wierszy (host panelu, y w dół).
  static let space = "widget"

  var body: some View {
    ZStack(alignment: .topLeading) {
      NotchShellShape(radius: canvas.radius, ear: canvas.ear)
        .fill(WidgetUI.shell)
        .frame(width: canvas.shellWidth + 2 * canvas.ear, height: canvas.shellHeight)
        .offset(x: canvas.shellX - canvas.ear)
      VStack(spacing: 0) {
        // Pas: klik poza elementami skrzydeł (D3: terminal najpilniejszego; stary demon: przypnij/odepnij).
        Color.clear.frame(height: canvas.bandHeight).contentShape(Rectangle())
          .onTapGesture { actions.bandTap() }
        // ROZWIJANIE (16.11): stałe pole treści pod pasem, zawsze obecne (w spoczynku 0 pt). Jego ramka rośnie razem
        // ze skorupą, a przycięcie do niej chowa treść pod pasem — treść nigdy nie wchodzi na pas ani nad niego.
        // Kontener treści (VStack, nie Group) wchodzi i wychodzi tylko przy rozwinięciu/zwinięciu, więc styl
        // odsłaniania (`reveal`) dotyczy wyłącznie tego ruchu; zmiana rodzaju treści w rozwiniętym to zwykłe przenikanie.
        ZStack(alignment: .top) {
          if let b = state.body {
            // „+” nad listą; otwarta karta pytania albo zgody ma pierwszeństwo i stoi nad polem i kartą „+”.
            let plusBelow = WidgetPlusStack.below(b.lines)
            VStack(spacing: 0) {
              if let p = plus, p.open, !plusBelow {
                PlusAgentView(plus: p, width: canvas.shellWidth, room: plusRoom, animate: animate, actions: actions)
              }
              if let l = b.lines {
                WidgetLinesView(body_: l, voiceTarget: voiceTarget, voiceLine: voiceLine, animate: animate,
                                actions: actions)
                if let p = plus, p.open, plusBelow {
                  PlusAgentView(plus: p, width: canvas.shellWidth, room: plusRoom, animate: animate, actions: actions)
                }
              } else {
                ExpandedView(body_: b, micActive: micActive, micSlot: micSlot, dictation: dictation, animate: animate,
                             actions: actions)
              }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .transition(revealTransition)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
      }
      .frame(width: canvas.shellWidth, height: canvas.shellHeight, alignment: .top)
      .clipShape(NotchBodyShape(radius: canvas.radius))
      .contentShape(NotchBodyShape(radius: canvas.radius))
      .onTapGesture { actions.shellTap() }
      .offset(x: canvas.shellX)
      // Skrzydła pasa poza przycięciem skorupy, w stałych punktach okna (D1): skorupa rośnie wokół nich.
      // `state.left/right` to strony FIZYCZNE; stronę śledzonych wskazuje `state.sides`.
      WidgetWingView(items: state.left, side: .left, pinned: false, animate: animate, mine: mine,
                     leftKind: state.leftKind, followHere: state.sides.followOnLeft, autoRings: autoRings,
                     daemonOffsetMs: daemonOffsetMs, plusVisible: state.plusVisible, actions: actions)
        .frame(width: canvas.leftWing, height: canvas.bandHeight, alignment: .trailing)
        .offset(x: leftX)
      WidgetWingView(items: state.right, side: .right, pinned: state.pinned && !mine, animate: animate, mine: mine,
                     leftKind: state.leftKind, followHere: !state.sides.followOnLeft, autoRings: autoRings,
                     daemonOffsetMs: daemonOffsetMs, plusVisible: state.plusVisible, actions: actions)
        .frame(width: canvas.rightWing, height: canvas.bandHeight, alignment: .trailing)
        .offset(x: rightX)
      if let th = state.tabHover { tabLabel(th) }
      if let g = ghost { ghostDot(g) }
      if let gb = glauka, state.body != nil { glaukaButton(gb) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .coordinateSpace(name: WidgetView.space)
    .animation(animate ? (canvas.motion == .wing ? WidgetView.wingMotion : WidgetView.shellMotion) : nil, value: canvas)
    // S4: treść pojawia się po TEJ SAMEJ krzywej co skorupa (wcześniej easeOut 0,18 s wyprzedzał ruch skorupy).
    .animation(animate ? WidgetView.shellMotion : nil, value: state.body?.kind)
    .animation(animate ? WidgetMotion.sine(0.14) : nil, value: state.tabHover)
    .environment(\.colorScheme, .dark)
  }

  /// Wejście i wyjście treści przy rozwinięciu/zwinięciu (`WidgetRevealStyle`): kurtyna = treść stoi pod pasem
  /// i tylko nabiera krycia; szuflada = treść przesunięta o własną wysokość w górę (pod pas, przycięta polem treści)
  /// i jedzie w dół po tej samej krzywej co dolna krawędź skorupy, więc jej dół trzyma się dołu skorupy.
  private var revealTransition: AnyTransition {
    switch reveal {
    case .curtain: return .opacity
    case .drawer: return .move(edge: .top)
    }
  }

  /// Tryb rundy 2 (demon z `mine`).
  private var mine: Bool { state.mine }

  /// WIDGET-R4: przycisk Glauki w punkcie z MOCore (`WidgetGlaukaButton.frame`), nad treścią; garb wystaje pod skorupę.
  private func glaukaButton(_ gb: WidgetGlaukaButtonState) -> some View {
    let f = WidgetGlaukaButton.frame(shellWidth: canvas.shellWidth, shellHeight: canvas.shellHeight, variant: gb.variant)
    return GlaukaButtonView(listening: gb.listening, bump: gb.variant == .bump, animate: animate, action: actions.glauka)
      .frame(width: f.width, height: f.height)
      .offset(x: canvas.shellX + f.minX, y: f.minY)
      // Zawsze nad skorupą: wstawiany z przejściem widok bez `zIndex` potrafił na chwilę trafić pod kształt skorupy
      // (zrzut 2a/2d: górna połowa garbu zakryta).
      .zIndex(10)
      .transition(.opacity)
  }

  /// Duch kropki pod kursorem w trakcie przeciągania (S1): punkt w układzie okna (y w dół), na wysokości pasa.
  private func ghostDot(_ g: WidgetGhost) -> some View {
    WidgetDotView(hue: g.hue)
      .shadow(color: g.hue.color.opacity(0.8), radius: 5)
      .position(x: g.x, y: canvas.bandHeight / 2)
      .allowsHitTesting(false)
  }

  private var leftX: CGFloat { canvas.leftWingX ?? canvas.shellX + canvas.bandPadding }
  private var rightX: CGFloat {
    canvas.rightWingX ?? canvas.shellX + canvas.shellWidth - canvas.bandPadding - canvas.rightWing
  }

  /// Etykieta pod pasem (D4): pod kropką grupy i pod stroną śledzonych — kto i co się dzieje
  /// („Following: Deck — working”). Środek nad elementem, ale nigdy poza oknem panelu (długi tekst przesuwa się do
  /// środka zamiast ucinać się na krawędzi okna).
  private func tabLabel(_ th: WidgetTabHover) -> some View {
    // FOLLOW §5.1: kropki mogą stać po lewej („Dots · Following”); nazwa liczy pozycję z ramki tej kropki.
    let left = th.side == .left
    let items = left ? state.left : state.right
    let zone = left ? CGRect(x: leftX + canvas.leftWing - WidgetBandLayout.width(items), y: 0,
                             width: WidgetBandLayout.width(items), height: canvas.bandHeight)
      : CGRect(x: rightX, y: 0, width: canvas.rightWing, height: canvas.bandHeight)
    let frames = WidgetBandLayout.frames(items, in: zone, leading: left)
    let cx = th.x ?? (th.index < frames.count ? frames[th.index].midX : zone.midX)
    let font = NSFont(name: "Inter Tight", size: 13) ?? .systemFont(ofSize: 13)
    let w = ceil((th.name as NSString).size(withAttributes: [.font: font]).width) + 16 + 2
    return GeometryReader { geo in
      Text(verbatim: th.name)
        .font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2).lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: WidgetListLayout.tabLabel)
        .background(Capsule().fill(WidgetUI.shell))
        .overlay(Capsule().strokeBorder(WidgetUI.hairline, lineWidth: 1))
        .fixedSize()
        .position(x: min(max(cx, w / 2 + 4), max(w / 2 + 4, geo.size.width - w / 2 - 4)),
                  y: canvas.bandHeight + WidgetListLayout.tabLabelGap + WidgetListLayout.tabLabel / 2)
    }
    .allowsHitTesting(false)
    .transition(.opacity)
  }

  /// Rozwinięcie i zwinięcie skorupy (R3 S4): easeInOutCubic — wolny start, szybki środek, wolny koniec. TEMPO 16.11:
  /// 0,20 s (było 0,40 s), czas bierze się z `WidgetCurve.expand`.
  /// Wcześniej (R2, D1) ease-in-out sine 0,32 s: za mało różnicy prędkości, by oko ją zobaczyło (`WidgetCurve`).
  static let shellMotion = WidgetMotion.curve(.expand)
  /// Zmiana szerokości skrzydeł w spoczynku (ANIM: ok. 0,25 s), ta sama krzywa.
  static let wingMotion = WidgetMotion.sine(0.25)
  /// Sprężyny sprzed R2 (zrzuty, zgodność).
  static let spring = Animation.spring(response: 0.34, dampingFraction: 0.86)
  static let wingSpring = Animation.spring(response: 0.25, dampingFraction: 0.9)
  /// Czas, po którym panel może się zmniejszyć po zwinięciu (ruch skorupy już stoi): z krzywej, nie stała.
  static let settleMs = WidgetCurve.expand.settleMs
}

/// Dane żywego widoku (kontroler przestawia, SwiftUI odświeża).
final class WidgetStore: ObservableObject {
  @Published var state = WidgetViewState.empty
  @Published var canvas = WidgetCanvas(shellWidth: 276, shellHeight: 32, bandHeight: 32, radius: 14)
  @Published var micActive = false
  /// Zamiennik mikrofonu (tor głosu, DT-8; ustawia integrator).
  @Published var micSlot: AnyView?
  /// Wiersz dyktowania (tor głosu; ustawia integrator przez `WidgetController.setDictation`).
  @Published var dictation: AnyView?
  /// Dodatkowa wysokość treści na drugą linię dyktowania (częściowa transkrypcja albo notka).
  @Published var dictationExtra: CGFloat = 0
  /// Wiersz głosu nagrywa dla tego agenta; częściowa transkrypcja albo notka mikrofonu.
  @Published var voiceTarget: String?
  @Published var voiceLine: String?
  /// R3: duch przeciąganej kropki, obwódki auto, zegar demona.
  @Published var ghost: WidgetGhost?
  /// Styl odsłaniania treści (ROZWIJANIE; kontroler czyta `widget.reveal.style` przy każdym rozwinięciu).
  @Published var reveal: WidgetRevealStyle = .curtain
  @Published var autoRings: [String: WidgetAutoRing] = [:]
  @Published var daemonOffsetMs: Double = 0
  /// WIDGET-R4: przycisk Glauki (nil = brak).
  @Published var glauka: WidgetGlaukaButtonState?
  /// „+”: stan pola i karty nowego agenta (nil = zamknięte).
  @Published var plus: WidgetPlus?
  @Published var plusRoom: CGFloat = .greatestFiniteMagnitude
}

/// Duch kropki taba w trakcie przeciągania (x w oknie panelu).
struct WidgetGhost: Equatable {
  var x: CGFloat
  var hue: WidgetHue
}

struct WidgetHostRoot: View {
  @ObservedObject var store: WidgetStore
  let actions: WidgetActions

  var body: some View {
    WidgetView(state: store.state, canvas: store.canvas, micActive: store.micActive, micSlot: store.micSlot,
               dictation: store.dictation, actions: actions, voiceTarget: store.voiceTarget,
               voiceLine: store.voiceLine, autoRings: store.autoRings, daemonOffsetMs: store.daemonOffsetMs,
               ghost: store.ghost, reveal: store.reveal, glauka: store.glauka, plus: store.plus,
               plusRoom: store.plusRoom)
  }
}

/// Host SwiftUI w panelu: pierwszy klik działa bez aktywacji aplikacji (panel nieaktywujący, K0-76).
final class WidgetHostingView: NSHostingView<WidgetHostRoot> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
