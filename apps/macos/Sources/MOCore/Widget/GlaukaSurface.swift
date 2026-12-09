// Runda 3 (specyfikacja §5.3, U2): rozmowa z Glauką na jednej czarnej powierzchni PO LEWEJ stronie postaci — bez ramek
// wewnątrz, bez dymków, nigdy po prawej. Czysta logika: miejsce i szerokość powierzchni z miejsca na ekranie oraz linia
// klawiszy osobno dla każdego stanu. Rysuje `GlaukaConversationSurface` (aplikacja).
import CoreGraphics
import Foundation

public enum GlaukaSurface {
  /// Forma wspólna: 360 pt, najmniej 300 pt — obok postaci i pod nią.
  public static let maxWidth: CGFloat = GlaukaExtensionLayout.maxWidth
  public static let minWidth: CGFloat = GlaukaExtensionLayout.minWidth
  public static let minBelow: CGFloat = GlaukaExtensionLayout.minWidth
  /// Powierzchnia ↔ postać.
  public static let gap: CGFloat = 6
  /// Najwyżej 320 pt wysokości (U2); dłuższa rozmowa przewija się w środku.
  public static let maxHeight: CGFloat = SurfaceTokens.maxHeight
  public static let radius: CGFloat = GlaukaExtensionLayout.radius
  /// Pod tą szerokością znika prawa część linii klawiszy (klawisz działa dalej). Forma 360 pt ją mieści (D3 = B).
  public static let rightKeysMinWidth: CGFloat = 300

  /// `room` = miejsce na ekranie od lewej krawędzi ekranu do lewej krawędzi postaci (bez marginesu).
  /// Obok postaci (po lewej), gdy mieści się ≥ 300 pt; inaczej pod postacią (prawe krawędzie równo), ≥ 200 pt.
  public static func fit(room: CGFloat) -> (width: CGFloat, below: Bool) {
    let beside = room - gap - GlaukaExtensionLayout.screenMargin
    if beside >= minWidth { return (min(maxWidth, beside), false) }
    // Pod postacią: od prawej krawędzi postaci w lewo (postać 52 pt dokłada miejsca).
    let under = room + GlaukaFloatPlacement.owl.width - GlaukaExtensionLayout.screenMargin
    return (min(maxWidth, max(minBelow, under)), true)
  }

  /// Wysokość przewijanej treści (rozmowa, szkice): to, co zostaje z 320 pt po wnętrzu, wierszu adresata i linii
  /// klawiszy z odstępami. Wiersz adresata i linia klawiszy nie przewijają się nigdy.
  public static var scrollCap: CGFloat {
    maxHeight - SurfaceTokens.padTop - SurfaceTokens.padBottom - SurfaceTokens.rowHeight
      - SurfaceTokens.keyLineHeight - SurfaceTokens.keyLineTop - 2 * SurfaceTokens.partGap
  }

  /// Wiersz adresata rozmowy: kropka w kolorze stanu i słowo stanu po prawej.
  public static func addresseeState(phase: GlaukaCapsulePhase, speaking: Bool) -> (word: String, dot: WidgetTabState) {
    switch phase {
    case .recording, .follow: return ("listening", .working)
    case .transcribing, .thinking: return ("thinking", .working)
    default: return speaking ? ("speaking", .working) : ("idle", .idle)
    }
  }

  /// Lewa krawędź powierzchni w układzie panelu postaci. Zawsze na lewo od prawej krawędzi postaci.
  /// Pod postacią przy lewej krawędzi ekranu (`room` jak w `fit`) powierzchnia nie wychodzi poza ekran: dosuwa się do
  /// marginesu i wystaje w prawo pod postacią.
  public static func x(owlLeft: CGFloat, width: CGFloat, below: Bool, room: CGFloat = .infinity) -> CGFloat {
    guard below else { return owlLeft - gap - width }
    let x = owlLeft + GlaukaFloatPlacement.owl.width - width
    return room.isFinite ? max(x, owlLeft - room + GlaukaExtensionLayout.screenMargin) : x
  }

  /// Pionowe miejsce powierzchni w panelu postaci (y w dół): górna krawędź ramki, jej wysokość i czy treść stoi przy
  /// dolnej krawędzi ramki. Powierzchnia pod postacią albo obok niej sięga do dołu panelu; przy dolnej krawędzi ekranu
  /// (`above`, panel rozciąga się nad postacią) ramka biegnie od góry panelu do dołu postaci, a treść rośnie w górę —
  /// inaczej panel ucina wszystko, co jest niżej niż postać.
  public static func slot(owlTop: CGFloat, owlHeight: CGFloat, panelHeight: CGFloat, below: Bool,
                          above: Bool) -> (y: CGFloat, height: CGFloat, alignBottom: Bool) {
    if above {
      let bottom = below ? owlTop - gap : owlTop + owlHeight
      return (0, max(0, bottom), true)
    }
    let top = below ? owlTop + owlHeight + gap : owlTop
    return (top, max(0, panelHeight - top), false)
  }

  /// Stan powierzchni do linii klawiszy.
  public enum State: Equatable, Sendable {
    case empty, conversation, recording, waiting, advisor
  }

  public static func state(phase: GlaukaCapsulePhase, hasExchanges: Bool, advisor: Bool) -> State {
    switch phase {
    case .recording, .follow: return .recording
    case .transcribing, .thinking: return .waiting
    default: break
    }
    if advisor { return .advisor }
    return hasExchanges ? .conversation : .empty
  }

  /// Barwa pozycji bez klawisza (zdanie stanu w miejscu klawiszy); nil = zwykłe słowo.
  public enum Tone: Equatable, Sendable { case muted, waiting, failed }

  public struct Key: Equatable, Sendable {
    public var key: String
    public var word: String
    public var tone: Tone?
    public init(_ key: String, _ word: String, tone: Tone? = nil) { self.key = key; self.word = word; self.tone = tone }
  }

  /// Linia klawiszy (specyfikacja §5.3, tabela): lewa część i prawa (prawa znika poniżej `rightKeysMinWidth`).
  public static func keys(_ s: State) -> (left: [Key], right: [Key]) {
    switch s {
    // Pozycja poboczna (⌘D speak) dosunięta do prawej krawędzi.
    case .empty: return ([Key("↵", "ask"), Key("esc", "")], [Key("⌘D", "speak")])
    case .conversation: return ([Key("↵", "ask"), Key("⌘N", "new chat"), Key("esc", "")], [Key("⌘D", "speak")])
    case .advisor: return ([Key("↵", "ask"), Key("esc", "")], [Key("⌘D", "speak")])
    case .recording: return ([Key("↵", "send"), Key("esc", "cancel")], [Key("", "type to write instead")])
    case .waiting: return ([Key("esc", "stop")], [])
    }
  }

  /// Co robi pozycja linii klawiszy rozmowy (klik w nią albo jej skrót). `esc` w czasie czekania przerywa pytanie
  /// (rozmowa zostaje), w pozostałych stanach zamyka rozmowę.
  public enum Action: Equatable, Sendable { case submit, talk, newChat, stop, close, write }

  public static func route(_ key: String, state: State) -> Action {
    switch key {
    case "↵": return .submit
    case "⌘D": return .talk
    case "⌘N": return .newChat
    case "esc": return state == .waiting ? .stop : .close
    default: return .write
    }
  }

  /// Prawa część linii klawiszy przy danej szerokości powierzchni.
  public static func showsRightKeys(width: CGFloat) -> Bool { width >= rightKeysMinWidth }
}
