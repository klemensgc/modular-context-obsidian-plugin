// Wspólny język powierzchni pod wcięciem: jedno źródło wartości dla lewej powierzchni (rozmowa z Glauką), treści
// skorupy i prawej powierzchni (rzeczy z innych Maków). Kroje, wiersze, odstępy, kolory, kropki stanu, znaki Maków
// i funkcje ustępowania długich nazw. Bez SwiftUI/AppKit: aplikacja rysuje to w `Widget/Surface/`.
// Kolory biorą wartości z `WidgetTokens` (tam jedyne zapisy szesnastkowe).
import CoreGraphics
import Foundation

public enum SurfaceTokens {
  // MARK: powierzchnia

  /// Forma: 360 pt; przy ciasnym ekranie zwęża się najwyżej do 300 pt.
  public static let width: CGFloat = 360
  public static let minWidth: CGFloat = 300
  /// Najwyżej 320 pt wysokości; dłuższa treść przewija się w środku.
  public static let maxHeight: CGFloat = 320
  /// Etap 3: większy panel People (rozmowa): 560 pt (najmniej 440), wysokość 300…520 pt. Tylko People; pozostałe
  /// karty pod wcięciem zachowują 360 × ≤320 (MULTIPLAYER-OD-NOWA §6 interpretacja 1).
  public static let peopleWidth: CGFloat = 560
  public static let peopleMinWidth: CGFloat = 440
  public static let peopleMinHeight: CGFloat = 300
  public static let peopleMaxHeight: CGFloat = 520
  public static let radius: CGFloat = 14
  /// Wnętrze: góra 11, boki 14, dół 10.
  public static let padTop: CGFloat = 11
  public static let padSide: CGFloat = 14
  public static let padBottom: CGFloat = 10
  /// Wiersz tytułu albo adresata, gdy jest pierwszym wierszem, stoi 8 pt od górnej krawędzi.
  public static let titleTop: CGFloat = 8
  /// Obrys powierzchni: żaden.
  public static let stroke: CGFloat = 0
  /// Cień: przesunięcie 10 pt w dół, rozmycie 28 pt, czerń 22%.
  public static let shadowY: CGFloat = 10
  public static let shadowBlur: CGFloat = 28
  public static let shadowAlpha: Double = 0.22
  /// Prawa powierzchnia stoi 8 pt za prawą krawędzią skorupy.
  public static let shellGap: CGFloat = 8
  /// Powierzchnia (lewa i prawa) zaczyna się 3 pt pod dolną krawędzią pasa.
  public static let bandGap: CGFloat = 3

  // MARK: krój

  /// Treść: JetBrains Mono 12 pt, interlinia 17 pt.
  public static let bodySize: CGFloat = 12
  public static let bodyLeading: CGFloat = 17
  /// Linia klawiszy: JetBrains Mono 11 pt, interlinia 16 pt (jedyny tekst poniżej 12 pt w powierzchni).
  public static let keySize: CGFloat = 11
  public static let keyLeading: CGFloat = 16
  /// Szerokość znaku kroju mono (12 pt i 11 pt) — do rachunku ustępowania.
  public static let charWidth: CGFloat = 7.2
  public static let keyCharWidth: CGFloat = 6.6

  // MARK: wiersze i odstępy

  /// Wiersz tytułu, adresata i listy.
  public static let rowHeight: CGFloat = 22
  /// Odstęp pod wierszem adresata albo tytułu.
  public static let titleGap: CGFloat = 3
  /// Kolumna znaku (`›`, `?`, `✓`) przed tekstem.
  public static let signColumn: CGFloat = 14
  /// Kolumna etykiety: tabela faktów (12 znaków) i krótka etykieta wiersza karty (najwyżej 5 znaków).
  public static let labelCol: CGFloat = 86
  public static let labelColShort: CGFloat = 36
  /// Między częściami (wymiany, bloki karty) i między rozmową a szkicem.
  public static let partGap: CGFloat = 6
  public static let draftGap: CGFloat = 12
  /// Linia klawiszy: wysokość, odstęp nad nią, odstęp między pozycjami, klawisz ↔ słowo.
  public static let keyLineHeight: CGFloat = 16
  public static let keyLineTop: CGFloat = 9
  /// Odstęp dokładany nad linią klawiszy w stosie, który sam stawia `partGap` między częściami (razem `keyLineTop`).
  public static var keyLineLift: CGFloat { keyLineTop - partGap }
  public static let keySpacing: CGFloat = 16
  public static let keyWordGap: CGFloat = 6
  /// Strzałka wyboru przy nazwie w wierszu adresata.
  public static let chevronSize: CGFloat = 9
  /// Odstęp w wierszu tytułu albo adresata: nazwa ↔ strzałka wyboru.
  public static let nameGap: CGFloat = 4
  /// Odstęp między słowami jednego wiersza karty: nazwa ↔ słowo stanu ↔ opis w wierszu tytułu, nazwa opcji ↔ jej opis.
  public static let wordGap: CGFloat = 12
  /// Kursor: blok 7 × 14 pt.
  public static let cursor = CGSize(width: 7, height: 14)
  /// Podświetlony wiersz listy (jedyne wypełnienie w środku obok podświetlonej opcji): promień 5, wystaje 6 pt.
  public static let highlightRadius: CGFloat = 5
  public static let highlightOutset: CGFloat = 6
  /// Przycisk decyzji (Allow / Deny w karcie zgody): 28 pt wysokości, dwa w jednym rzędzie z odstępem 8 pt, promień 6,
  /// tekst 10 pt od boków, skrót klawisza w przycisku po prawej. Jedyne pełne tło w karcie obok podświetlenia.
  public static let buttonHeight: CGFloat = 28
  public static let buttonGap: CGFloat = 8
  public static let buttonRadius: CGFloat = 6
  public static let buttonPad: CGFloat = 10
  /// Skrót klawisza w jasnym przycisku decyzji: tekst przycisku w 62% krycia.
  public static let buttonKeyAlpha: Double = 0.62
  /// Hamulec w wierszu tytułu: kwadrat 8 × 8 pt, promień 2, pole trafienia 22 × 22 pt.
  public static let stopIcon: CGFloat = 8
  public static let stopRadius: CGFloat = 2
  public static let stopHit: CGFloat = 22
  /// Podgląd pracy na innym Macu: ostatnie 9 wierszy; góra zanika na 16 pt, gdy wcześniejsze są ukryte.
  public static let liveRows = 9
  public static let fadeHeight: CGFloat = 16
  /// Krycie wierszy pracy przy zerwanym podglądzie (`not live`).
  public static let staleAlpha: Double = 0.85
  /// Skrót promptu w karcie sterowania: najwyżej 2 wiersze, cięty na końcu.
  public static let controlPromptLines = 2
  /// Wiersz klucz–wartość (`code` w karcie pytania): etykieta w kolumnie 72 pt za kolumną znaku.
  public static let keyColumn: CGFloat = 72
  /// Tarcza przy `verified by Tailscale`: znak 9,5 pt w kolumnie znaku.
  public static let shieldSize: CGFloat = 9.5

  // MARK: kropka stanu

  /// Kropka w powierzchni i w liście: 6 pt; 8 pt do nazwy; 14 pt od krawędzi czerni.
  public static let dot: CGFloat = 6
  public static let dotToName: CGFloat = 8
  public static let rowEdge: CGFloat = 14
  /// Kropka w pasie: 7 pt.
  public static let bandDot: CGFloat = 7
  /// Pierścień adresata: 2 pt przerwy, 1,5 pt; przy niewybranym szkicu 32% krycia.
  public static let ringGap: CGFloat = 2
  public static let ringWidth: CGFloat = 1.5
  public static let ringDimAlpha: Double = 0.32
  /// Kropka agenta, do którego nie da się pisać (wiersz przygaszony): 45% krycia.
  public static let unusableDotAlpha: Double = 0.45

  /// Barwa kropki stanu. Agent, który skończył, ma zieloną kropkę (w pasie, na listach i w wierszach); zieleń
  /// potwierdzeń w treści to osobna sprawa (`confirmation`).
  public static func dot(_ s: WidgetTabState) -> WidgetRGB {
    switch s {
    case .working: return WidgetTokens.cu
    case .needs: return WidgetTokens.amber
    case .stuck: return WidgetTokens.red
    case .done: return WidgetTokens.green
    case .idle: return WidgetTokens.dim
    }
  }

  // MARK: kolory tekstu

  /// Tekst główny, nazwy 600.
  public static let text = WidgetTokens.tx
  /// Wartość i stan po prawej, słowo w linii klawiszy, znak `›` między nazwami jest `muted`.
  public static let value = WidgetTokens.tx2
  /// Przygaszone: podpowiedź, róg z czasem, nieczynny agent, linia klawiszy bez fokusu.
  public static let muted = WidgetTokens.dim
  /// Stany: praca (miedź), czeka na Ciebie (bursztyn), błąd (czerwień).
  public static let working = WidgetTokens.cu
  public static let waiting = WidgetTokens.amber
  public static let failed = WidgetTokens.red
  /// Potwierdzenie (`✓ sent`, `✓ allowed`) ma kolor zwykłej wartości, bez zieleni.
  public static let confirmation = WidgetTokens.tx2
  /// Pierścień adresata i podświetlenie wiersza.
  public static let ring = WidgetTokens.addresseeRing
  public static let highlight = WidgetTokens.rowHighlight
  /// Tło powierzchni.
  public static let fill = WidgetTokens.shell

  // MARK: znaki Maków

  /// Rodzaj znaku Maca: bryła w komórce 27 × 22 pt (mini i Studio; laptop to ekran i podstawa niżej).
  public enum MacSign: String, CaseIterable, Sendable {
    case mini, studio

    public var body: CGSize {
      switch self {
      case .mini: return CGSize(width: 23, height: 13)
      case .studio: return CGSize(width: 19, height: 21)
      }
    }

    public var radius: CGFloat {
      switch self {
      case .mini: return 4
      case .studio: return 5
      }
    }

    /// Położenie bryły w komórce (od lewej, od góry).
    public var origin: CGPoint {
      switch self {
      case .mini: return CGPoint(x: 2, y: 4.5)
      case .studio: return CGPoint(x: 4, y: 0.5)
      }
    }
  }

  /// Laptop: ekran 21 × 14 pt.
  public static let laptopScreen = CGSize(width: 21, height: 14)
  public static let macCell = CGSize(width: 27, height: 22)
  /// Twarz Glauki w komórce pasa: głowa z uszami zajmuje w klatce spoczynku arkusza około 58% szerokości (środek),
  /// od 3% wysokości w dół.
  public static let bandFaceWidthShare: CGFloat = 0.58
  public static let bandFaceTopShare: CGFloat = 0.03
  /// Podstawa laptopa: 27 × 1,75 pt.
  public static let laptopBase = CGSize(width: 27, height: 1.75)
  /// Znak w wierszu listy: skala 0,815.
  public static let macSignListScale: CGFloat = 0.815

  // MARK: znaki Maków w pasie

  /// Odstęp między komórkami znaków w prawym skrzydle.
  public static let macCellGap: CGFloat = 8
  /// Obrys znaku: 1,25 pt; zwykły, przy otwartej powierzchni tego Maca i bez kontaktu (z przygaszoną etykietą).
  public static let macSignStroke: CGFloat = 1.25
  public static let macSignLine = WidgetTokens.macSign
  public static let macSignOpen = WidgetTokens.tx
  public static let macSignAway = WidgetTokens.macSignAway
  public static let macSignAwayLabel = WidgetTokens.macSignAwayLabel
  /// Kropka stanu przy znaku: `bandDot` w czarnym pierścieniu 2 pt, wystaje 3 pt w prawo i 2 pt w dół poza komórkę.
  /// Krążek `?` ma wymiary krążka przy głowie osoby (`WidgetPersonAskLayout`).
  public static let bandDotRing: CGFloat = 2
  public static let bandDotOut = CGSize(width: 3, height: 2)
  /// `+N` za ostatnim znakiem: 15 pt szerokości (dwa znaki 12 pt), 8 pt od znaku.
  public static let macMoreWidth: CGFloat = 15
  public static let macMoreGap: CGFloat = 8

  /// Budżet szerokości znaków w prawym skrzydle z szerokości ekranu (pt).
  public static func macWingBudget(screenWidth w: CGFloat) -> CGFloat {
    w < 1500 ? 168 : (w < 1700 ? 192 : 216)
  }
}

// MARK: - Ustępowanie długich nazw

/// Kolejność ustępowania, gdy wiersz albo linia klawiszy się nie mieści. Cięcie zawsze na końcu, z wielokropkiem.
public enum SurfaceYield {
  public static let ellipsis = "…"
  /// Nazwa Maca w wierszu adresata nie ustępuje poniżej 6 znaków (z wielokropkiem).
  public static let macMinChars = 6

  /// Tekst przycięty na końcu do `max` znaków (z wielokropkiem).
  public static func cut(_ s: String, to max: Int) -> String {
    guard s.count > max else { return s }
    guard max > 1 else { return max == 1 ? ellipsis : "" }
    return String(s.prefix(max - 1)) + ellipsis
  }

  /// Ile znaków 12 pt mieści się w treści powierzchni o szerokości `width`.
  public static func bodyChars(width: CGFloat) -> Int {
    Int(((width - 2 * SurfaceTokens.padSide) / SurfaceTokens.charWidth).rounded(.down))
  }

  /// Wiersz adresata: `mac › agent` po lewej, strzałka, stan po prawej. Stan i strzałka zostają zawsze; najpierw
  /// ustępuje nazwa Maca (do 6 znaków), potem nazwa agenta.
  public static func addressee(mac: String?, agent: String, state: String, width: CGFloat = SurfaceTokens.width)
    -> (mac: String?, agent: String)
  {
    // Strzałka 9 pt + 8 pt do stanu + kropka 6 pt i 8 pt odstępu.
    let fixed = SurfaceTokens.chevronSize + SurfaceTokens.dotToName + SurfaceTokens.dot + SurfaceTokens.dotToName
    let room = Int(((width - 2 * SurfaceTokens.padSide - fixed) / SurfaceTokens.charWidth).rounded(.down)) - state.count
    guard let m = mac, !m.isEmpty else { return (nil, cut(agent, to: max(1, room))) }
    let n = names(mac: m, agent: agent, room: room)
    return (n.mac, n.agent)
  }

  /// `mac › agent` w `room` znakach: najpierw ustępuje nazwa Maca (do 6 znaków), potem nazwa agenta. Ta sama
  /// kolejność w wierszu adresata i w wierszu tytułu podglądu.
  public static func names(mac m: String, agent: String, room: Int) -> (mac: String, agent: String) {
    let sep = " › "
    if m.count + sep.count + agent.count <= room { return (m, agent) }
    let macRoom = max(min(m.count, macMinChars), room - sep.count - agent.count)
    let mm = cut(m, to: macRoom)
    let agentRoom = room - sep.count - mm.count
    return (mm, cut(agent, to: max(1, agentRoom)))
  }

  /// Wiersz listy: kropka, nazwa, projekt, stan. Kropka i stan zostają; najpierw znika projekt, potem ustępuje nazwa.
  public static func listRow(name: String, project: String?, state: String, width: CGFloat = SurfaceTokens.width)
    -> (name: String, project: String?)
  {
    let fixed = SurfaceTokens.rowEdge * 2 + SurfaceTokens.dot + SurfaceTokens.dotToName * 3
    let room = Int(((width - fixed) / SurfaceTokens.charWidth).rounded(.down)) - state.count
    if let p = project, !p.isEmpty {
      if name.count + p.count <= room { return (name, p) }
      if name.count < room { return (name, cut(p, to: room - name.count)) }
    }
    return (cut(name, to: max(1, room)), nil)
  }

  /// Szerokość pozycji linii klawiszy (klawisz, 6 pt, słowo).
  public static func keyWidth(_ k: GlaukaSurface.Key) -> CGFloat {
    let chars = CGFloat(k.key.count + k.word.count) * SurfaceTokens.keyCharWidth
    return chars + (k.key.isEmpty || k.word.isEmpty ? 0 : SurfaceTokens.keyWordGap)
  }

  /// Szerokość części linii klawiszy (16 pt między pozycjami).
  public static func keysWidth(_ ks: [GlaukaSurface.Key]) -> CGFloat {
    guard !ks.isEmpty else { return 0 }
    return ks.reduce(0) { $0 + keyWidth($1) } + CGFloat(ks.count - 1) * SurfaceTokens.keySpacing
  }

  /// Linia klawiszy przy danej szerokości: ustępuje prawa część, potem `⌘C`, potem `⇥`, na końcu słowo przy `↵`
  /// (nazwa Maca albo osoby) jest cięte na końcu. `↵` ze słowem i `esc` zostają zawsze. Klawisze działają dalej.
  public static func keyLine(_ line: GlaukaKeyLine, width: CGFloat = SurfaceTokens.width) -> GlaukaKeyLine {
    let room = width - 2 * SurfaceTokens.padSide
    func total(_ l: GlaukaKeyLine) -> CGFloat {
      keysWidth(l.left) + (l.right.isEmpty ? 0 : SurfaceTokens.keySpacing + keysWidth(l.right))
    }
    var l = line
    if total(l) <= room { return l }
    l.right = []
    for drop in ["⌘C", "⇥"] where total(l) > room {
      l.left.removeAll { $0.key == drop }
    }
    if total(l) > room, let i = l.left.firstIndex(where: { $0.key == "↵" }) {
      let over = total(l) - room
      let cutChars = Int((over / SurfaceTokens.keyCharWidth).rounded(.up))
      let w = l.left[i].word
      l.left[i].word = cutWord(w, by: cutChars)
    }
    return l
  }

  /// Słowo przy `↵`: tnie nazwę (pierwsze słowo po czasowniku) i zostawia `· no one is asked`.
  static func cutWord(_ w: String, by n: Int) -> String {
    let parts = w.components(separatedBy: " · ")
    let head = parts[0]
    let tail = parts.count > 1 ? " · " + parts.dropFirst().joined(separator: " · ") : ""
    // Czasownik zostaje („run on”, „queue for”, „ask”), cięta jest nazwa po nim.
    var words = head.components(separatedBy: " ")
    guard let name = words.last, words.count > 1 else { return cut(head, to: max(1, head.count - n)) + tail }
    words[words.count - 1] = cut(name, to: max(1, name.count - n))
    return words.joined(separator: " ") + tail
  }
}
