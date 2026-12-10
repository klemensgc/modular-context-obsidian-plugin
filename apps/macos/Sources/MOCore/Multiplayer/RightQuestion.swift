// Karta pytania od osoby po prawej pod wcięciem jako dane do rysunku: ten sam model co ekran `asks you` w Ustawieniach
// (`MultiplayerQuestionPane.make(…, notch:)` z `MultiplayerPanel`), tu tylko rozkład na wiersze przy szerokości karty
// 300…360 pt, linia klawiszy po regule ustępowania i wysokość z `SurfaceTokens`. Logiki wysyłki tu nie ma: odpowiedź,
// odmowa, `seen` i wynik idą przez `MultiplayerPanel` tymi samymi trasami co w Ustawieniach.
//
// Zasady, które ten plik pilnuje (testy w `RightQuestionTests`):
//   · wiersze treści nie ustępują, tylko się zawijają w kolumnie tekstu (35 znaków przy 300 pt, 44 przy 360 pt);
//     cytat pytania i wynik pokazują najwyżej 9 wierszy, pole odpowiedzi ostatnie 6;
//   · w linii klawiszy odliczanie (`expires m:ss`) nie ustępuje nigdy; miejsce robi mu najpierw słowo przy `esc`;
//     w zdaniu stanu pierwsza ustępuje część po ` · `; klawisz, który wysyła, `decline` i `retry` zostają zawsze;
//   · wysokość liczy się z tokenów: tytuł, wiersze po 17 pt, odstępy 6 pt, linia klawiszy, wnętrze; ponad
//     `SurfaceTokens.maxHeight` maleje okno cytatu (przewija się w środku), potem pole pokazuje mniej ostatnich
//     wierszy, więc karta nie jest ucięta;
//   · bez fokusu pole nie ma kursora, a linia klawiszy jest przygaszona (pozycje dalej są przyciskami);
//   · zdarzenie klawiatury okna idzie przez `MultiplayerPanel.questionKey` jako `MPKeyEvent` do tej samej trasy co
//     w Ustawieniach, ale wyłącznie przy stojącym pytaniu: bez niego (pytanie czeka na status) żaden klawisz nie
//     dociera do sekcji Multiplayera, `esc` zamyka kartę; sam Enter, spacja i powtórzenie klawisza nic nie wysyłają;
//   · pole pytania do osoby (`.draft`) ma rozkład pola odpowiedzi, wysłane pytania (`.asked`) to wiersze ze znakiem `→`;
//   · prośba do Twojego agenta (`ask-agent`) ma własną kartę (`RightRequest`): propozycja to sesja pod fokusem ekranu
//     zgody, „Allow” działa tylko wtedy, gdy ten ekran ma `allow` w linii klawiszy i minęła przerwa od pokazania wyboru,
//     a o sesji karta mówi najwyżej to, co wcięcie pokazuje w wierszu tego agenta.
//   · pod wcięciem pytanie od osoby rysuje karta wiadomości (`RightMessage`): nagłówek z imieniem, tarczą i czasem,
//     wiadomość jako dymek, pole odpowiedzi i trzy przyciski; tożsamość i zakres z usługi tylko pod rozwiniętą tarczą.
//     Szkic agenta (`MultiplayerAnswerDraftModel`) startuje wyłącznie z kliknięcia „Draft with agent”; jego kroki,
//     wysyłka i odmowa to przyciski bez fokusu klawiatury (`takesKeyboardFocus(message:)`). Wysokość
//     liczy się z tokenów i pomiaru tekstu; ponad `SurfaceTokens.maxHeight` dymki i pole przewijają się w środku.
//     `RightQuestion.screen` (dawny rozkład wierszami) zostaje dla testów i ekranu w Ustawieniach.
import CoreGraphics
import Foundation

/// Wiersz karty pytania po prawej.
public enum RightQuestionRow: Equatable, Sendable {
  /// 6 pt.
  case gap
  /// Tarcza i tekst (`verified by Tailscale · <login>`), jeden wiersz.
  case shield(String)
  /// `code` w kolumnie 72 pt i wartość.
  case kv(key: String, value: String)
  /// Wiersze w kolumnie tekstu (zawinięte), bez znaku.
  case text([String], MPTone)
  /// Wiersze ze znakiem w kolumnie znaku: cytat pytania (`?`), odpowiedź (`✓`), powód (`✗`), niewysłany tekst (`›`),
  /// co wyjdzie (`→`). `cap` = najwięcej wierszy widocznych naraz (reszta przewija się, dół zanika).
  case signed(sign: String, signTone: MPTone, bold: Bool, lines: [String], tone: MPTone, cap: Int)
  /// Pole odpowiedzi albo powodu: znak `›` (miedź przy fokusie), ostatnie 6 wierszy tekstu, kursor przy fokusie.
  case field(lines: [String], placeholder: String?, focused: Bool)

  /// Wysokość wiersza (pt).
  public var height: CGFloat {
    let l = SurfaceTokens.bodyLeading
    switch self {
    case .gap: return SurfaceTokens.partGap
    case .shield, .kv: return l
    case let .text(rows, _): return CGFloat(max(1, rows.count)) * l
    case let .signed(_, _, _, rows, _, cap): return CGFloat(min(cap, max(1, rows.count))) * l
    case let .field(rows, _, _): return CGFloat(min(RightQuestion.fieldRows, max(1, rows.count))) * l
    }
  }
}

/// Linia klawiszy karty: pozycje (każda jest przyciskiem), zdanie stanu w miejscu linii albo odliczanie po prawej.
public struct RightQuestionKeys: Equatable, Sendable {
  public var keys: [MPKey]
  public var sentence: String?
  public var sentenceTone: MPTone
  /// Pełne zdanie (podpowiedź i opis dla czytnika), gdy linia pokazuje skrót.
  public var sentenceFull: String?
  public var side: MPSide?

  /// Tekst linii do testów: pozycje i zdanie rozdzielone `|`.
  public var text: String {
    ((sentence.map { [$0] } ?? []) + keys.map { $0.word.isEmpty ? $0.label : "\($0.label) \($0.word)" }
      + (side.map { [$0.text] } ?? [])).joined(separator: "|")
  }
}

/// Przycisk karty pytania bez legendy klawiszy: słowo, pozycja linii klawiszy, którą uruchamia (ta sama trasa co klik
/// w pozycję linii), wygląd i czy bierze fokus klawiatury (przyciski zgody i wysyłki nigdy).
public struct RightQuestionButton: Equatable, Sendable {
  public enum Role: Equatable, Sendable { case primary, secondary, quiet }
  public var title: String
  public var key: MPKey
  public var role: Role
  public var takesKeyboardFocus: Bool
}

/// Zdanie stanu pod treścią karty bez legendy klawiszy (pełne słowa, zawijane przez układ) i jego barwa.
public struct RightQuestionNote: Equatable, Sendable {
  public var text: String
  public var tone: MPTone
  /// Wiersze przy szerokości karty (do wysokości; rysunek zawija sam w tej samej kolumnie).
  public var lines: Int
}

/// Karta pytania przy danej szerokości.
public struct RightQuestionScreen: Equatable, Sendable {
  public var name: String
  public var state: String
  public var stateTone: MPTone
  public var rows: [RightQuestionRow]
  /// Pełny tekst każdego wiersza (nil przy odstępie, tarczy i kodzie): bez legendy klawiszy widok rysuje go jako
  /// zdanie zawijane przez układ w tej samej kolumnie, a `rows` niosą tylko liczbę wierszy do wysokości.
  public var texts: [String?] = []
  public var keys: RightQuestionKeys
  /// Bez legendy klawiszy: zdania stanu (pełne słowa) i rząd przycisków ze słowami w miejscu linii klawiszy.
  public var notes: [RightQuestionNote] = []
  public var buttons: [RightQuestionButton] = []
  /// Te same przyciski w wierszach: gdy nie mieszczą się w jednym przy szerokości karty, reszta stoi niżej.
  public var buttonRows: [[RightQuestionButton]] = []
  public var focused: Bool
  /// Wysokość karty bez legendy klawiszy (zdania stanu i rząd przycisków); okno stoi na niej w obu trybach.
  public var height: CGFloat
  /// Wysokość karty z linią klawiszy („Show keyboard hints”); niższa albo równa `height`.
  public var hintsHeight: CGFloat = 0
  public var accessibility: String
}

public enum RightQuestion {
  /// Pole odpowiedzi rośnie do 6 wierszy; cytat i wynik pokazują najwyżej 9.
  public static let fieldRows = 6
  public static let quoteRows = SurfaceTokens.liveRows
  /// Okno cytatu nie maleje poniżej 3 wierszy, gdy karta przekroczyłaby `SurfaceTokens.maxHeight`.
  static let minRows = 3

  /// Karta z modelu panelu (`MultiplayerPanel.questionModel(notch:)`) przy szerokości `width`.
  public static func screen(_ m: MultiplayerPaneModel, width: CGFloat, focused: Bool) -> RightQuestionScreen {
    let cols = MultiplayerQuestionPane.columns(width)
    var rows: [RightQuestionRow] = []
    var texts: [String?] = []
    for l in m.lines {
      switch l {
      case .gap: rows.append(.gap); texts.append(nil)
      case let .shield(t): rows.append(.shield(t)); texts.append(nil)
      case let .kv(k, v, _): rows.append(.kv(key: k, value: v)); texts.append(nil)
      case let .text(t, tone): rows.append(.text(wrap(t, cols: cols), tone)); texts.append(t)
      case let .quote(t, done):
        rows.append(.signed(sign: "?", signTone: done ? .dim : .amber, bold: true, lines: wrap(t, cols: cols),
                            tone: done ? .tx2 : .tx, cap: quoteRows))
        texts.append(t)
      case let .signed(sign, t, signTone, tone):
        rows.append(.signed(sign: sign, signTone: signTone, bold: false, lines: wrap(t, cols: cols), tone: tone, cap: quoteRows))
        texts.append(t)
      case let .answerField(t, placeholder, f):
        // Kolumna o jeden znak węższa: kursor za ostatnim znakiem mieści się w wierszu.
        let lines = t.isEmpty ? [] : Array(wrap(t, cols: cols - 1).suffix(fieldRows))
        rows.append(.field(lines: lines, placeholder: t.isEmpty ? placeholder : nil, focused: f && focused))
        texts.append(t)
      case let .draft(t, placeholder, f, _, _, _):
        // Pole pytania do osoby (powierzchnia People): ten sam rozkład co pole odpowiedzi.
        let lines = t.isEmpty ? [] : Array(wrap(t, cols: cols - 1).suffix(fieldRows))
        rows.append(.field(lines: lines, placeholder: t.isEmpty ? placeholder : nil, focused: f && focused))
        texts.append(t)
      case let .asked(r):
        // Wysłane pytanie: `→` (miedź, gdy coś trwa), tekst i stan po ` · `; z fokusem całe, bez fokusu dwa wiersze.
        let tail = ([r.word] + (r.rest.map { [$0] } ?? [])).filter { !$0.isEmpty }.joined(separator: " ")
        let body = tail.isEmpty ? r.text : "\(r.text) · \(tail)"
        rows.append(.signed(sign: "→", signTone: r.dot ? .copper : .dim, bold: false, lines: wrap(body, cols: cols),
                            tone: r.quiet ? .tx2 : .tx, cap: r.focused ? quoteRows : 2))
        texts.append(body)
      default:
        // Ekran pytania nie ma innych wierszy; gdyby się pojawiły, karta ich nie rysuje.
        break
      }
    }
    let keys = keyLine(m, width: width)
    let notes = plainNotes(m, width: width)
    let buttons = m.keys.map(button)
    let buttonRows = RightQuestion.buttonRows(buttons, room: width - 2 * SurfaceTokens.padSide)
    // Bez legendy klawiszy: zdania stanu (każde po odstępie linii klawiszy) i rząd przycisków zamiast linii klawiszy.
    let noteLines = CGFloat(notes.reduce(0) { $0 + $1.lines })
    let notesHeight: CGFloat = notes.isEmpty ? 0 : SurfaceTokens.keyLineTop + noteLines * SurfaceTokens.bodyLeading
    let rowCount = CGFloat(buttonRows.count)
    let buttonsHeight: CGFloat = SurfaceTokens.keyLineTop + rowCount * buttonRow + max(0, rowCount - 1) * SurfaceTokens.buttonGap
    let plainBottom = notesHeight + buttonsHeight
    let hintsBottom = SurfaceTokens.keyLineTop + SurfaceTokens.keyLineHeight
    let chrome = SurfaceTokens.titleTop + SurfaceTokens.rowHeight + SurfaceTokens.titleGap
      + max(plainBottom, hintsBottom) + SurfaceTokens.padBottom
    // Powierzchnia ma najwyżej `maxHeight`: nadmiar zabiera okno cytatu (przewija się w środku, najmniej 3 wiersze).
    var over = chrome + rows.reduce(0) { $0 + $1.height } - SurfaceTokens.maxHeight
    for (i, r) in rows.enumerated() where over > 0 {
      guard case let .signed(sign, signTone, bold, lines, tone, cap) = r, lines.count > minRows else { continue }
      let shown = min(cap, lines.count)
      let cut = min(shown - minRows, Int((over / SurfaceTokens.bodyLeading).rounded(.up)))
      guard cut > 0 else { continue }
      rows[i] = .signed(sign: sign, signTone: signTone, bold: bold, lines: lines, tone: tone, cap: shown - cut)
      over -= CGFloat(cut) * SurfaceTokens.bodyLeading
    }
    // Dalej pole odpowiedzi: pokazuje mniej ostatnich wierszy (najmniej 3).
    for (i, r) in rows.enumerated() where over > 0 {
      guard case let .field(lines, placeholder, f) = r, lines.count > minRows else { continue }
      let cut = min(lines.count - minRows, Int((over / SurfaceTokens.bodyLeading).rounded(.up)))
      rows[i] = .field(lines: Array(lines.suffix(lines.count - cut)), placeholder: placeholder, focused: f)
      over -= CGFloat(cut) * SurfaceTokens.bodyLeading
    }
    // Ostatnia rezerwa (dwa wiersze przycisków bez legendy klawiszy przy 300 pt): okno cytatu do 2 wierszy.
    for (i, r) in rows.enumerated() where over > 0 {
      guard case let .signed(sign, signTone, bold, lines, tone, cap) = r, min(cap, lines.count) > 2 else { continue }
      let shown = min(cap, lines.count)
      let cut = min(shown - 2, Int((over / SurfaceTokens.bodyLeading).rounded(.up)))
      rows[i] = .signed(sign: sign, signTone: signTone, bold: bold, lines: lines, tone: tone, cap: shown - cut)
      over -= CGFloat(cut) * SurfaceTokens.bodyLeading
    }
    let height = chrome + rows.reduce(0) { $0 + $1.height }
    let who = m.title == "…" ? "a person" : m.title
    return RightQuestionScreen(name: m.title, state: m.state, stateTone: m.stateTone, rows: rows, texts: texts, keys: keys,
                               notes: notes, buttons: buttons, buttonRows: buttonRows, focused: focused, height: height,
                               hintsHeight: height - max(plainBottom, hintsBottom) + hintsBottom,
                               accessibility: "Question from \(who): \(m.state)")
  }

  // MARK: przyciski i zdania stanu (bez legendy klawiszy)

  /// Wysokość rzędu przycisków (mały przycisk aplikacji).
  public static let buttonRow = CGFloat(ButtonTokens.heightSmall)

  /// Akcje zgody i wysyłki: odpowiedź, wysyłka pokazanego tekstu, odmowa (oba kroki), ponowienie zapisu, zgoda na
  /// prośbę do agenta. Ich przyciski nie biorą fokusu klawiatury, więc ani Enter, ani spacja ich nie naciśnie.
  public static func isConsent(_ a: MPAction) -> Bool {
    switch a {
    case .sendAnswer, .sendAsShown, .armDecline, .sendDecline, .retry, .allowAgent, .allowChanges,
         .sendQuestion, .sendQuestionAsShown, .previewQuestion:
      return true
    default:
      return false
    }
  }

  /// Jedyna decyzja o fokusie klawiatury przycisków kart po prawej: przyciski zgody i wysyłki nigdy.
  public static func takesKeyboardFocus(_ a: MPAction) -> Bool { !isConsent(a) }

  /// Szacunek szerokości małego przycisku (krój przycisków 13 pt, pole z obu stron; cichy bez obrysu i z mniejszym
  /// polem); zawyżony, żeby wiersz nigdy nie wyszedł poza kartę.
  static func estimate(_ b: RightQuestionButton) -> CGFloat {
    CGFloat(b.title.count) * 8 + (b.role == .quiet ? 14 : 26)
  }

  /// Przyciski w wierszach w kolejności linii: kolejny przechodzi niżej, gdy nie mieści się w szerokości.
  static func buttonRows(_ bs: [RightQuestionButton], room: CGFloat) -> [[RightQuestionButton]] {
    var out: [[RightQuestionButton]] = []
    var cur: [RightQuestionButton] = [], used: CGFloat = 0
    for b in bs {
      let w = estimate(b)
      if !cur.isEmpty, used + SurfaceTokens.buttonGap + w > room { out.append(cur); cur = []; used = 0 }
      used += (cur.isEmpty ? 0 : SurfaceTokens.buttonGap) + w
      cur.append(b)
    }
    if !cur.isEmpty { out.append(cur) }
    return out.isEmpty ? [[]] : out
  }

  /// Pozycja linii klawiszy jako przycisk ze słowem (to samo `MPKey`, więc klik idzie tą samą trasą).
  static func button(_ k: MPKey) -> RightQuestionButton {
    let title: String, role: RightQuestionButton.Role
    switch k.action {
    case .sendAnswer: (title, role) = ("Send answer", .primary)
    case .sendAsShown: (title, role) = ("Send as shown", .primary)
    case .sendDecline: (title, role) = ("Decline", .primary)
    case .armDecline: (title, role) = ("Decline", .secondary)
    case .retry: (title, role) = ("Try again", .secondary)
    case .copyAnswer: (title, role) = ("Copy answer", .secondary)
    case .copyText: (title, role) = ("Copy your text", .secondary)
    case .back: (title, role) = (k.word == "edit" ? "Edit" : "Back", .secondary)
    case .later: (title, role) = (k.word == "later" ? "Later" : "Close", .quiet)
    default: (title, role) = (sentenceCase(k.word.isEmpty ? k.label : k.word), .secondary)
    }
    return RightQuestionButton(title: title, key: k, role: role, takesKeyboardFocus: takesKeyboardFocus(k.action))
  }

  /// Zdania stanu pełnymi słowami: zdanie modelu (zapis, błąd) i czas do wygaśnięcia.
  static func plainNotes(_ m: MultiplayerPaneModel, width: CGFloat) -> [RightQuestionNote] {
    let cols = Int(((width - 2 * SurfaceTokens.padSide) / SurfaceTokens.charWidth).rounded(.down))
    var out: [(String, MPTone)] = []
    if let s = m.sentence { out.append((sentenceCase(s.text), s.tone)) }
    if let side = m.side {
      let t = side.text.hasPrefix("expires ") ? "Expires in " + side.text.dropFirst("expires ".count) : sentenceCase(side.text)
      out.append((t, side.tone == .amber ? .amber : .tx2))
    }
    return out.map { RightQuestionNote(text: $0.0, tone: $0.1, lines: max(1, wrap($0.0, cols: cols).count)) }
  }

  static func sentenceCase(_ s: String) -> String {
    guard let f = s.first else { return s }
    return f.uppercased() + s.dropFirst()
  }

  // MARK: linia klawiszy

  /// Szerokość pozycji w kroju 11 pt (klawisz, 6 pt, słowo).
  static func width(_ k: MPKey) -> CGFloat {
    CGFloat(k.label.count + k.word.count) * SurfaceTokens.keyCharWidth + (k.word.isEmpty ? 0 : SurfaceTokens.keyWordGap)
  }

  static func width(_ ks: [MPKey]) -> CGFloat {
    ks.isEmpty ? 0 : ks.reduce(0) { $0 + width($1) } + CGFloat(ks.count - 1) * SurfaceTokens.keySpacing
  }

  static func width(_ s: String) -> CGFloat { CGFloat(s.count) * SurfaceTokens.keyCharWidth }

  /// Linia klawiszy przy szerokości karty. Kolejność ustępowania: kopiowanie, słowo przy `esc`; w zdaniu stanu część
  /// po ` · `, potem cięcie na końcu. Odliczanie, klawisz wysyłki, `decline` i `retry` zostają.
  public static func keyLine(_ m: MultiplayerPaneModel, width w: CGFloat) -> RightQuestionKeys {
    let room = w - 2 * SurfaceTokens.padSide
    if let s = m.sentence {
      let keys = m.visibleKeys
      let fixed = width(keys) + (keys.isEmpty ? 0 : SurfaceTokens.keySpacing)
      var text = s.text
      if fixed + width(text) > room, let head = text.components(separatedBy: " · ").first, head != text { text = head }
      if fixed + width(text) > room {
        text = SurfaceYield.cut(text, to: max(1, Int(((room - fixed) / SurfaceTokens.keyCharWidth).rounded(.down))))
      }
      return RightQuestionKeys(keys: keys, sentence: text, sentenceTone: s.tone, sentenceFull: text == s.text ? nil : s.text,
                               side: nil)
    }
    var keys = m.keys
    let sideW = m.side.map { SurfaceTokens.keySpacing + width($0.text) } ?? 0
    func over() -> Bool { width(keys) + sideW > room }
    if over() { keys.removeAll { $0.action == .copyAnswer || $0.action == .copyText } }
    if over(), let i = keys.firstIndex(where: { $0.stroke == .esc }) { keys[i].word = "" }
    return RightQuestionKeys(keys: keys, sentence: nil, sentenceTone: .dim, sentenceFull: nil, side: m.side)
  }

  // MARK: zawijanie

  /// Tekst zawinięty na słowach w `cols` znakach (słowo dłuższe niż wiersz łamie się w środku); łamanie wiersza
  /// z tekstu zostaje.
  public static func wrap(_ s: String, cols: Int) -> [String] {
    let n = max(1, cols)
    var out: [String] = []
    for para in s.split(separator: "\n", omittingEmptySubsequences: false) {
      var line = ""
      for word in para.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
        var w = word
        if line.isEmpty {
          // Pierwsze słowo w wierszu (także puste: kilka spacji pod rząd zostaje).
        } else if line.count + 1 + w.count <= n {
          line += " " + w
          continue
        } else {
          out.append(line)
          line = ""
        }
        while w.count > n {
          out.append(String(w.prefix(n)))
          w = String(w.dropFirst(n))
        }
        line = w
      }
      out.append(line)
    }
    return out
  }
}

// MARK: - karta wiadomości od osoby pod wcięciem (rozmowa ze szkicem agenta)

/// Przycisk albo klikalny element karty wiadomości. Każdy idzie do `MultiplayerPanel.messageRun`, który woła te same
/// trasy co ekran pytania w Ustawieniach (odpowiedź, odmowa, druga zgoda) albo trasy szkicu (`inbox/{id}/draft*`).
public enum RightMessageAction: Equatable, Sendable {
  /// Tarcza przy imieniu: rozwija i zwija tożsamość nadawcy i zakres na karcie.
  case shield
  /// Strzałka w polu odpowiedzi: wysyła wpisany tekst (ta sama trasa co „Send answer”).
  case sendReply
  /// „Draft with agent”: agent tego Maca pisze szkic odpowiedzi; nic nie wychodzi.
  case draft
  /// „Decline”: krok odmowy z opcjonalnym powodem.
  case decline
  /// „Later”: karta się zamyka, wiadomość czeka.
  case later
  /// „Stop”: agent przestaje pisać szkic.
  case stop
  /// „Send”: wysyła tekst szkicu (po poprawkach) trasą odpowiedzi.
  case send
  /// „Draft again”: nowy szkic.
  case draftAgain
  /// „Discard”: szkic znika, karta wraca do wiadomości.
  case discard
  /// Klik w tekst szkicu: od tej chwili pisanie poprawia szkic.
  case editDraft
  /// „Try again” po nieudanym szkicu.
  case tryAgain
  /// „Send as shown” po maskowaniu.
  case sendAsShown
  /// „Edit” po maskowaniu: z powrotem do tekstu.
  case edit
  /// „Decline” w kroku odmowy.
  case sendDecline
  /// „Back” z kroku odmowy.
  case back
  /// „Try again” po nieudanym zapisie (503 `not-saved`).
  case retry
  /// „Copy”: wysłana odpowiedź albo niewysłany tekst do schowka.
  case copy
  /// „Done”: karta się zamyka.
  case done
}

/// Przycisk karty wiadomości: słowo, akcja, wygląd i czy bierze fokus klawiatury (zgoda, wysyłka, odmowa i szkic nigdy).
public struct RightMessageButton: Equatable, Sendable {
  public enum Role: Equatable, Sendable { case primary, secondary, quiet }
  public var title: String
  public var action: RightMessageAction
  public var role: Role
  public var takesKeyboardFocus: Bool

  init(_ title: String, _ action: RightMessageAction, _ role: Role) {
    self.title = title
    self.action = action
    self.role = role
    takesKeyboardFocus = RightQuestion.takesKeyboardFocus(message: action)
  }
}

/// Dymek rozmowy.
public struct RightMessageBubble: Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    /// Wiadomość od osoby, po lewej.
    case incoming
    /// Szkic agenta albo tekst po maskowaniu: po prawej, przerywana linia, nic jeszcze nie wyszło.
    case draft
    /// Agent czyta: po prawej, przerywana linia, przygaszony tekst z kropkami.
    case reading
    /// Wysłana odpowiedź: pełny dymek po prawej.
    case outgoing
  }
  public var style: Style
  public var text: String
  /// Szkic przyjmuje pisanie (kursor za ostatnim znakiem).
  public var editing: Bool
  /// Klik w tekst zaczyna poprawianie szkicu.
  public var editable: Bool
  /// Wysokość całego tekstu (pt) przy szerokości tekstu dymka.
  public var textHeight: CGFloat
  /// Wysokość widocznej części tekstu (reszta przewija się w środku dymka).
  public var shownHeight: CGFloat
  public var scrolls: Bool { textHeight > shownHeight }
  /// Wysokość dymka z polem wewnętrznym.
  public var height: CGFloat { shownHeight + 2 * RightMessageTokens.bubblePadV }
}

/// Wiersz tożsamości pod tarczą: etykieta (pusta przy pierwszym wierszu i liniach zakresu) i wartość.
public struct RightMessageIdentityLine: Equatable, Sendable {
  public var label: String
  public var value: String
  public var strong: Bool
  public var tone: MPTone
  /// Wysokość wiersza przy szerokości kolumny wartości.
  public var height: CGFloat
}

/// Część karty pod nagłówkiem, w kolejności rysunku. `top` = odstęp nad częścią.
public enum RightMessagePart: Equatable, Sendable {
  /// Tożsamość pod tarczą; `shown` < suma wierszy = reszta przewija się w środku (wąska karta).
  case identity([RightMessageIdentityLine], shown: CGFloat)
  case bubble(RightMessageBubble)
  /// Podpis pod dymkiem (po prawej pod szkicem i wysłaną odpowiedzią).
  case caption(String, MPTone, height: CGFloat)
  /// Pole odpowiedzi albo powodu: tekst (pokazany koniec), podpowiedź, strzałka wysyłki.
  case field(text: String, placeholder: String, arrow: Bool, arrowLit: Bool, textHeight: CGFloat, shownHeight: CGFloat)
  /// Zdanie stanu.
  case note(String, MPTone, height: CGFloat)
  /// Rząd przycisków (zawija się niżej, gdy się nie mieści); `note` stoi obok w tym samym rzędzie.
  case buttons([[RightMessageButton]], note: String?)

  public var height: CGFloat {
    switch self {
    case let .identity(_, shown):
      return shown + 2 * RightMessageTokens.identityPadV
    case let .bubble(b): return b.height
    case let .caption(_, _, h), let .note(_, _, h): return h
    case let .field(_, _, _, _, _, shown): return max(RightMessageTokens.fieldMin, shown + 2 * RightMessageTokens.fieldPadV)
    case let .buttons(rows, _):
      let n = CGFloat(max(1, rows.count))
      return n * RightMessageTokens.buttonRow + (n - 1) * RightMessageTokens.buttonGap
    }
  }
}

/// Wymiary karty wiadomości (rodzina „okienkowa”: krój Inter Tight albo systemowy, czarna powierzchnia wcięcia).
public enum RightMessageTokens {
  public static let padTop: CGFloat = 12
  public static let padSide: CGFloat = 14
  public static let padBottom: CGFloat = 12
  public static let header: CGFloat = SurfaceTokens.rowHeight
  /// Odstęp między częściami i między dymkami.
  public static let gap: CGFloat = 10
  public static let threadGap: CGFloat = 6
  public static let captionGap: CGFloat = 4
  public static let bubblePadV: CGFloat = 8
  public static let bubblePadH: CGFloat = 11
  public static let bubbleRadius: CGFloat = 13
  public static let bubbleTail: CGFloat = 4
  /// Najszerszy dymek wiadomości i odpowiedzi; szkic może być szerszy.
  public static let bubbleShare: CGFloat = 0.86
  public static let draftShare: CGFloat = 0.94
  public static let identityPadV: CGFloat = 9
  public static let identityPadH: CGFloat = 11
  public static let identityLabel: CGFloat = 64
  public static let fieldMin: CGFloat = 32
  public static let fieldPadV: CGFloat = 7
  public static let fieldPadLeading: CGFloat = 11
  public static let fieldPadTrailing: CGFloat = 5
  public static let arrow: CGFloat = 22
  /// Pole pokazuje najwyżej tyle wierszy (koniec tekstu), reszta jest nad nim.
  public static let fieldLines = 4
  public static let buttonRow = CGFloat(ButtonTokens.heightSmall)
  public static let buttonGap: CGFloat = 8
  /// Tekst wiadomości i szkicu, podpisy i zdania stanu (pt).
  public static let body: CGFloat = 13
  public static let small: CGFloat = 12
  public static let title: CGFloat = 14
  /// Najmniej wierszy widocznych w dymku, gdy karta nie mieści się w `SurfaceTokens.maxHeight`.
  public static let minBubbleLines = 3
}

/// Wysokość tekstu (pt) przy szerokości i rozmiarze kroju. Aplikacja mierzy krojem karty; testy biorą `estimate`.
public typealias RightMessageMeasure = (_ text: String, _ width: CGFloat, _ size: CGFloat) -> CGFloat

/// Karta wiadomości przy danej szerokości.
public struct RightMessageScreen: Equatable, Sendable {
  public var id: String
  public var name: String
  /// Tarcza przy imieniu stoi (karta usługi przyszła) i czy jest rozwinięta.
  public var shield: Bool
  public var shieldOpen: Bool
  /// Czas do wygaśnięcia w rogu (`9 min`, poniżej 2 minut `1:42`) albo godzina wyniku.
  public var corner: String
  public var cornerTone: MPTone
  /// Kolejka wiadomości tej osoby (`1 of 2`).
  public var queue: String?
  public var parts: [RightMessagePart]
  public var height: CGFloat
  public var accessibility: String

  /// Przyciski karty w kolejności rysunku (do testów i opisu).
  public var buttons: [RightMessageButton] {
    parts.flatMap { p -> [RightMessageButton] in if case let .buttons(rows, _) = p { return rows.flatMap { $0 } } else { return [] } }
  }
  /// Zdania stanu i podpisy (do testów).
  public var notes: [String] {
    parts.compactMap { p -> String? in
      switch p {
      case let .note(t, _, _), let .caption(t, _, _): return t
      case let .buttons(_, n): return n
      default: return nil
      }
    }
  }
  public var bubbles: [RightMessageBubble] {
    parts.compactMap { p -> RightMessageBubble? in if case let .bubble(b) = p { return b } else { return nil } }
  }
  public var identity: [RightMessageIdentityLine] {
    parts.flatMap { p -> [RightMessageIdentityLine] in if case let .identity(l, _) = p { return l } else { return [] } }
  }
  public var field: (text: String, placeholder: String)? {
    for p in parts { if case let .field(t, ph, _, _, _, _) = p { return (t, ph) } }
    return nil
  }
}

public enum RightMessage {
  /// Wysokość wiersza kroju karty (szacunek do testów; aplikacja mierzy krojem).
  public static func lineHeight(_ size: CGFloat) -> CGFloat { (size * 1.3).rounded(.up) }

  /// Szacunek wysokości tekstu bez kroju: średnia szerokość znaku 0,56 rozmiaru, łamanie na słowach.
  public static func estimate(_ t: String, _ w: CGFloat, _ size: CGFloat) -> CGFloat {
    let cols = max(1, Int(w / (size * 0.56)))
    return CGFloat(max(1, RightQuestion.wrap(t, cols: cols).count)) * lineHeight(size)
  }

  /// Zdanie nieudanego szkicu według klasy błędu (nil = bez „Try again”: na tym Macu nie ma agentów).
  public static func failure(_ f: MPAnswerDraft.Failure) -> String {
    switch f {
    case .noAgents: return "No agents are running on this Mac. Write the reply yourself."
    case .runnerMissing: return "modularOS can’t find Claude Code to write a draft."
    case .timeout: return "The draft took too long."
    case .tooLong: return "The draft came out too long."
    case .other: return "The draft didn’t work."
    }
  }

  /// „Reading 6 agents…”, dopóki liczba nieznana „Reading your agents…”.
  public static func reading(_ n: Int) -> String {
    n <= 0 ? "Reading your agents…" : (n == 1 ? "Reading 1 agent…" : "Reading \(n) agents…")
  }

  public static let nothingSent = "Nothing is sent yet."
  public static let draftCaption = "Draft · not sent · click the text to edit"
  public static let editingCaption = "Draft · not sent · type to change it"
  public static let limitedNote = "Written without your past prompts."
  public static let shortenedNote = "The service shortened this answer."
  public static let replyPlaceholder = "Write a reply…"

  /// Czas w rogu: pełne minuty w górę, poniżej dwóch minut `m:ss` w bursztynie (`2:00` jeszcze nie).
  public static func corner(_ ms: Double) -> (String, MPTone) {
    let s = Int((ms / 1000).rounded(.up))
    if s < 120 { return (MultiplayerQuestionPane.clock(ms), .amber) }
    // Okno 24 h: od godziny w górę pełne godziny.
    if s >= 3600 { return ("\(Int((Double(s) / 3600).rounded(.up))) h", .dim) }
    return ("\(Int((Double(s) / 60).rounded(.up))) min", .dim)
  }

  /// Karta z ekranu pytania (`MPQuestionState`) i szkicu tej wiadomości. Rozkład i wysokość liczy się tu; rysunek
  /// stawia każdą część na wysokości z modelu, więc wyrysowana karta ma dokładnie `height`.
  public static func screen(_ q: MPQuestionState, draft d: MultiplayerAnswerDraftModel?, editing: Bool, shieldOpen: Bool,
                            now: Double, zone: TimeZone = .current, width: CGFloat,
                            measure: RightMessageMeasure = estimate) -> RightMessageScreen {
    let T = RightMessageTokens.self
    let room = width - 2 * T.padSide
    let inText = room * T.bubbleShare - 2 * T.bubblePadH
    let draftText = room * T.draftShare - 2 * T.bubblePadH
    let line13 = measure("A", 1_000, T.body)
    var out = RightMessageScreen(id: q.id, name: "…", shield: false, shieldOpen: false, corner: "", cornerTone: .dim,
                                 queue: nil, parts: [], height: 0, accessibility: "")
    func note(_ t: String, _ tone: MPTone) -> RightMessagePart { .note(t, tone, height: measure(t, room, T.small)) }
    func caption(_ t: String, _ tone: MPTone) -> RightMessagePart { .caption(t, tone, height: measure(t, room, T.small)) }
    func bubble(_ style: RightMessageBubble.Style, _ t: String, editing: Bool = false, editable: Bool = false) -> RightMessagePart {
      let w = style == .incoming || style == .outgoing ? inText : draftText
      let h = measure(t.isEmpty ? " " : t, w, T.body)
      return .bubble(RightMessageBubble(style: style, text: t, editing: editing, editable: editable, textHeight: h, shownHeight: h))
    }
    func field(_ t: String, _ placeholder: String, arrow: Bool) -> RightMessagePart {
      let textW = room - T.fieldPadLeading - T.fieldPadTrailing - (arrow ? T.arrow + 8 : 0)
      let h = measure(t.isEmpty ? placeholder : t, textW, T.body)
      let cap = CGFloat(T.fieldLines) * line13
      return .field(text: t, placeholder: placeholder, arrow: arrow,
                    arrowLit: arrow && !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    textHeight: h, shownHeight: min(h, cap))
    }
    func buttons(_ bs: [RightMessageButton], note: String? = nil) -> RightMessagePart {
      .buttons(RightQuestion.messageRows(bs, room: room - (note.map { RightQuestion.estimateText($0) + T.buttonGap } ?? 0)), note: note)
    }

    var parts: [RightMessagePart] = []
    guard let c = q.card else {
      // Karta usługi jeszcze nie przyszła (albo czeka na status): bez niczego od osoby, samo zamknięcie.
      if let s = q.sentence { parts.append(note(RightQuestion.sentenceCase(s), q.sentenceTone)) }
      parts.append(buttons([RightMessageButton("Later", .later, .quiet)]))
      return finish(out, parts, width: width)
    }
    let who = MultiplayerPane.clean(c.from.displayName)
    out.name = who.isEmpty ? "…" : who
    out.shield = true
    out.shieldOpen = shieldOpen
    if q.count > 1 { out.queue = "\(q.position) of \(q.count)" }
    let quote = MultiplayerQuestionPane.cleanMultiline(c.quote)
    let result = MultiplayerQuestionPane.outcome(q, now: now)
    let left = MultiplayerQuestionPane.remaining(q, now: now)
    if result == nil {
      (out.corner, out.cornerTone) = corner(left)
    } else if let h = MultiplayerQuestionPane.hour(c.decidedAt, zone: zone), result == "answered" || result == "declined" {
      out.corner = h
    }
    if shieldOpen {
      // Tożsamość i zakres: te same dane co dawne wiersze karty, widoczne na życzenie. Zakres z usługi, bez zmian.
      let valueW = room - 2 * T.identityPadH - T.identityLabel
      let fullW = room - 2 * T.identityPadH
      var lines: [RightMessageIdentityLine] = []
      if c.from.verified {
        lines.append(RightMessageIdentityLine(label: "", value: "Verified by Tailscale", strong: true, tone: .tx,
                                              height: measure("Verified by Tailscale", fullW, T.small)))
      }
      let login = MultiplayerPane.clean(c.from.login)
      lines.append(RightMessageIdentityLine(label: "account", value: login, strong: false, tone: .tx2,
                                            height: measure(login, valueW, T.small)))
      let words = c.from.keyWords ?? "—"
      lines.append(RightMessageIdentityLine(label: "code", value: words, strong: false, tone: .tx2,
                                            height: measure(words, valueW, T.small)))
      for s in c.scope {
        let t = MultiplayerPane.clean(s).trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { continue }
        lines.append(RightMessageIdentityLine(label: "", value: t, strong: false, tone: .dim, height: measure(t, fullW, T.small)))
      }
      parts.append(.identity(lines, shown: lines.reduce(0) { $0 + $1.height }))
    }
    parts.append(bubble(.incoming, quote))

    switch result {
    case "answered"?:
      let a = c.answer.map { MultiplayerQuestionPane.cleanMultiline($0.text) } ?? ""
      parts.append(bubble(.outgoing, a.isEmpty ? "(empty answer)" : a))
      if c.withheld != nil { parts.append(caption("Held back · \(who) won’t get it", .amber)) }
      else { parts.append(caption(c.answerReadAt != nil ? "Delivered ✓✓" : "Sent ✓", .dim)) }
      if c.answer?.truncated == true { parts.append(note(shortenedNote, .dim)) }
      parts.append(buttons((c.answer == nil ? [] : [RightMessageButton("Copy", .copy, .secondary)]) + [RightMessageButton("Done", .done, .quiet)]))
    case "declined"?:
      let r = MultiplayerPane.clean(c.declineText ?? "")
      parts.append(note(r.isEmpty ? "Declined · \(who) sees that you declined" : "Declined · \(who) sees “\(r)”", .dim))
      parts.append(buttons([RightMessageButton("Done", .done, .quiet)]))
    case let s?:
      let t: String
      switch s {
      case "expired": t = "Expired · nothing was sent"
      case "canceled": t = "\(who) took the message back · nothing was sent"
      default: t = "Closed · nothing was sent"
      }
      parts.append(note(t, s == "expired" ? .red : .dim))
      parts.append(buttons((q.answer.isEmpty ? [] : [RightMessageButton("Copy", .copy, .secondary)]) + [RightMessageButton("Done", .done, .quiet)]))
    case nil:
      switch q.step {
      case .reason:
        parts.append(field(q.reason, MultiplayerPane.fit("Reason for \(who) (optional)", "Reason (optional)", max: 40), arrow: false))
        parts.append(note("\(who) sees this line · 80 characters at most", .dim))
        parts.append(buttons([RightMessageButton("Decline", .sendDecline, .primary), RightMessageButton("Back", .back, .secondary)]))
      case let .reconfirm(masked, hits, _):
        parts.append(bubble(.draft, masked))
        parts.append(caption(hits > 1 ? "\(hits) values leave as [redacted:…]" : "Leaves as shown above", .amber))
        parts.append(note("Nothing was sent yet. Only this text leaves.", .dim))
        parts.append(buttons([RightMessageButton("Send as shown", .sendAsShown, .primary), RightMessageButton("Edit", .edit, .secondary)]))
      case .answer:
        let phase = d?.taskId == q.id ? d?.phase ?? .none : .none
        switch phase {
        case .starting, .drafting:
          parts.append(bubble(.reading, reading(d?.draft?.agentsRead ?? 0)))
          parts.append(buttons([RightMessageButton("Stop", .stop, .secondary)], note: nothingSent))
        case .ready:
          let text = d?.text ?? ""
          parts.append(bubble(.draft, text, editing: editing, editable: true))
          parts.append(caption(editing ? editingCaption : draftCaption, .dim))
          if d?.limited == true { parts.append(note(limitedNote, .dim)) }
          if d?.draft?.truncated == true { parts.append(note(shortenedNote, .dim)) }
          if text.count > MultiplayerQuestionPane.answerMax { parts.append(note("Too long · 16,000 characters at most", .red)) }
          parts.append(buttons([RightMessageButton("Send", .send, .primary), RightMessageButton("Draft again", .draftAgain, .quiet),
                                RightMessageButton("Discard", .discard, .quiet)]))
        default:
          parts.append(field(q.answer, replyPlaceholder, arrow: true))
          var bs: [RightMessageButton] = []
          switch phase {
          case let .failed(f):
            parts.append(note(failure(f), .amber))
            if f != .noAgents { bs.append(RightMessageButton("Try again", .tryAgain, .secondary)) }
          case .refused, .unreachable:
            parts.append(note(failure(.other), .amber))
            bs.append(RightMessageButton("Try again", .tryAgain, .secondary))
          default:
            bs.append(RightMessageButton("Draft with agent", .draft, .primary))
          }
          if q.answer.count > MultiplayerQuestionPane.answerMax { parts.append(note("Too long · 16,000 characters at most", .red)) }
          parts.append(buttons(bs + [RightMessageButton("Decline", .decline, .secondary), RightMessageButton("Later", .later, .quiet)]))
        }
      }
    }
    // Zdanie zapisu (wysyłka w drodze, odmowa usługi) i ponowienie po nieudanym zapisie.
    if result == nil {
      let s: (String, MPTone)? = q.saving ? ("Sending…", .dim) : q.sentence.map { (RightQuestion.sentenceCase($0), q.sentenceTone) }
      if let s {
        let at = parts.lastIndex { if case .buttons = $0 { return true } else { return false } } ?? parts.count
        parts.insert(note(s.0, s.1), at: at)
        if q.retry, case let .buttons(rows, n)? = parts.last {
          parts[parts.count - 1] = buttons([RightMessageButton("Try again", .retry, .secondary)] + rows.flatMap { $0 }, note: n)
        }
      }
    }
    return finish(out, parts, width: width)
  }

  /// Odstęp nad częścią: dymki i podpisy rozmowy bliżej siebie, reszta co `gap`.
  public static func top(_ p: RightMessagePart, after prev: RightMessagePart?) -> CGFloat {
    guard let prev else { return RightMessageTokens.gap }
    switch (prev, p) {
    case (.bubble, .bubble): return RightMessageTokens.threadGap
    case (.bubble, .caption): return RightMessageTokens.captionGap
    case (.caption, .note), (.note, .note): return RightMessageTokens.captionGap
    default: return RightMessageTokens.gap
    }
  }

  /// Wysokość z tokenów; ponad `SurfaceTokens.maxHeight` maleje najpierw dymek wiadomości (najmniej 3 wiersze), potem
  /// dymek szkicu albo odpowiedzi, potem pole (obie części przewijają się w środku), więc karta nigdy nie jest ucięta.
  static func finish(_ s: RightMessageScreen, _ parts: [RightMessagePart], width: CGFloat) -> RightMessageScreen {
    var s = s
    var parts = parts
    let T = RightMessageTokens.self
    func total() -> CGFloat {
      var h = T.padTop + T.header + T.padBottom
      for (i, p) in parts.enumerated() { h += top(p, after: i == 0 ? nil : parts[i - 1]) + p.height }
      return h
    }
    let line = lineHeight(T.body)
    for pass in 0..<3 {
      for (i, p) in parts.enumerated() {
        let over = total() - SurfaceTokens.maxHeight
        guard over > 0 else { break }
        switch (pass, p) {
        case (0, .bubble(var b)) where b.style == .incoming, (1, .bubble(var b)) where b.style != .incoming:
          let floor = min(b.textHeight, CGFloat(T.minBubbleLines) * line)
          b.shownHeight = max(floor, b.shownHeight - over)
          parts[i] = .bubble(b)
        case let (2, .field(t, ph, a, lit, th, sh)):
          parts[i] = .field(text: t, placeholder: ph, arrow: a, arrowLit: lit, textHeight: th, shownHeight: max(min(th, line), sh - over))
        default: break
        }
      }
    }
    // Dalej tożsamość pod tarczą (przewija się w środku, najmniej dwa wiersze).
    for (i, p) in parts.enumerated() where total() > SurfaceTokens.maxHeight {
      guard case let .identity(lines, shown) = p else { continue }
      let floor = lines.prefix(2).reduce(0) { $0 + $1.height }
      parts[i] = .identity(lines, shown: max(floor, shown - (total() - SurfaceTokens.maxHeight)))
    }
    // Ostatnia rezerwa: oba dymki do jednego wiersza.
    for (i, p) in parts.enumerated() where total() > SurfaceTokens.maxHeight {
      guard case var .bubble(b) = p else { continue }
      b.shownHeight = max(min(b.textHeight, line), b.shownHeight - (total() - SurfaceTokens.maxHeight))
      parts[i] = .bubble(b)
    }
    s.parts = parts
    s.height = total()
    let state = parts.compactMap { p -> String? in if case let .note(t, _, _) = p { return t } else { return nil } }.first
    s.accessibility = "Message from \(s.name == "…" ? "a person" : s.name)" + (state.map { ": \($0)" } ?? "")
    return s
  }
}

extension RightQuestion {
  /// Przyciski karty wiadomości, które nie biorą fokusu klawiatury: wysyłka, odmowa, druga zgoda, ponowienie i każdy
  /// krok szkicu agenta (start, stop, nowy, odrzucenie). Ani Enter, ani spacja ich nie naciśnie.
  public static func isConsent(message a: RightMessageAction) -> Bool {
    switch a {
    case .sendReply, .draft, .decline, .stop, .send, .draftAgain, .discard, .editDraft, .tryAgain, .sendAsShown,
         .sendDecline, .retry:
      return true
    case .shield, .later, .edit, .back, .copy, .done:
      return false
    }
  }

  /// Jedyna decyzja o fokusie klawiatury przycisków karty wiadomości.
  public static func takesKeyboardFocus(message a: RightMessageAction) -> Bool { !isConsent(message: a) }

  /// Szacunek szerokości zdania drobnym krojem (12 pt) obok przycisków.
  static func estimateText(_ s: String) -> CGFloat { CGFloat(s.count) * 6.4 }

  /// Szacunek szerokości małego przycisku (Inter Tight 14 pt, średnio ok. 5,5 pt na znak; liczone 6,5 i pole z obu
  /// stron), lekko zawyżony, żeby wiersz nie wyszedł za kartę, a trzy przyciski stanu wyjściowego mieściły się przy 300 pt.
  static func estimate(_ b: RightMessageButton) -> CGFloat {
    CGFloat(b.title.count) * 6.5 + (b.role == .quiet ? 14 : 28)
  }

  static func messageRows(_ bs: [RightMessageButton], room: CGFloat) -> [[RightMessageButton]] {
    var out: [[RightMessageButton]] = []
    var cur: [RightMessageButton] = [], used: CGFloat = 0
    for b in bs {
      let w = estimate(b)
      if !cur.isEmpty, used + RightMessageTokens.buttonGap + w > room { out.append(cur); cur = []; used = 0 }
      used += (cur.isEmpty ? 0 : RightMessageTokens.buttonGap) + w
      cur.append(b)
    }
    if !cur.isEmpty { out.append(cur) }
    return out.isEmpty ? [[]] : out
  }
}

// MARK: - prośba do Twojego agenta pod wcięciem

/// Sesja na liście „Choose another” karty prośby.
public struct RightRequestChoice: Equatable, Sendable {
  public var sid: String
  public var name: String
  /// Projekt sesji z listy usługi (nazwa folderu), może być pusty.
  public var project: String
  /// `idle`, `working` albo `unknown` (usługa nie podała stanu).
  public var state: String
  /// Ta sesja jest teraz propozycją karty.
  public var selected: Bool
}

/// Karta prośby osoby do Twojego agenta (`ask-agent`) po prawej pod wcięciem: kto prosi i kiedy, treść, propozycja
/// sesji z jednym zdaniem o tym, czym się zajmuje, zakres zgody tej propozycji (linie usługi, te same co w Ustawieniach)
/// i stan po decyzji. Czyste dane z `MPAgentRequestState` i modelu ekranu w Ustawieniach (`MultiplayerAgentRequestPane`):
/// które przyciski działają, rozstrzyga linia klawiszy tamtego ekranu, więc karta nie ma własnej drogi zgody.
public struct RightRequestCard: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    /// Karta usługi jeszcze nie przyszła.
    case loading
    /// Czeka na decyzję (Allow, Choose another, Decline).
    case pending
    /// Krok odmowy: opcjonalny powód i „Decline”.
    case reason
    /// Zgoda zapisana: sesja odpowiada albo czeka, aż będzie wolna.
    case answering
    /// Odpowiedź gotowa albo odebrana.
    case answered
    /// Skończone bez odpowiedzi (odmowa, wygaśnięcie, wycofanie, błąd, zatrzymanie).
    case ended
    /// Etap 2: agent, który odpowiada, mówi, że to praca do zrobienia („Start an agent”).
    case proposal
    /// Etap 2: agent pyta Ciebie („Reply”) i pole odpowiedzi.
    case ownerAsk, ownerReply
    /// Etap 2: odpowiedź agenta czeka na Twoje „Send” („Hold answers for review”).
    case held
  }

  public var id: String
  public var name: String
  /// Czas od doręczenia (`now`, `2m`, `1h`).
  public var time: String
  public var question: String
  public var phase: Phase
  /// Propozycja: sesja pod fokusem ekranu zgody (nil = żadna sesja nie jest wybrana).
  public var answerFrom: String?
  /// Jedno zdanie o propozycji: to, co wcięcie pokazuje w wierszu tego agenta, albo stan i projekt z listy usługi.
  public var doing: String?
  /// Zakres zgody dla propozycji (linie usługi; skrót zgody obejmuje dokładnie tę treść).
  public var scope: [String]
  /// Sesje Claude Code dopuszczone przez usługę (kolejność usługi).
  public var choices: [RightRequestChoice]
  /// „Allow” zatwierdzi teraz propozycję (stoi w linii klawiszy ekranu zgody i minęła przerwa od pokazania wyboru).
  public var canAllow: Bool
  /// „Allow” stoi, ale wybór dopiero co się zmienił (przycisk ożywa po przerwie).
  public var allowSoon: Bool
  public var canDecline: Bool
  /// Ani jedna sesja Claude Code tu nie odpowie (zostaje zadanie Codexa w Ustawieniach albo odmowa).
  public var noSession: Bool
  /// Zdanie stanu po decyzji (`Main is answering`, `Answer sent`, `Declined`) i jego barwa.
  public var status: String?
  public var statusTone: MPTone
  /// Jedna linia błędu albo zapisu (`saving…`) i czy „Try again” ją powtarza.
  public var sentence: String?
  public var sentenceTone: MPTone
  public var canRetry: Bool
  /// Powód odmowy w kroku `reason`.
  public var reason: String
  /// Praca trwa i da się ją zatrzymać.
  public var canStop: Bool
  /// Odliczanie do wygaśnięcia (`expires 9:58`) przed decyzją.
  public var expires: String?
  public var expiresTone: MPTone
  /// Druga linia pod zdaniem stanu (po zgodzie, gdy sesja jeszcze nie bierze promptu: `It tries for 10 min.`).
  public var statusNote: String?
  /// Etap 2: „Allow” = Twój agent odpowiada (`canAllowAgent`); nil `agentLine` = może, inaczej zdanie, czemu nie.
  public var canAllowAgent: Bool = false
  /// Zgoda dla agenta uzbrojona (sekunda po pokazaniu propozycji).
  public var agentReady: Bool = false
  public var agentLine: String?
  /// Projekty, które agent przeczyta (nazwy folderów).
  public var agentProjects: [String] = []
  /// „Start an agent” (propozycja agenta) albo „Start a new agent instead” (zajęta sesja).
  public var canStart: Bool = false
  public var startTitle: String = "Start an agent"
  /// Odpowiedź osoby tutaj na pytanie agenta (krok `ownerReply`).
  public var reply: String = ""
}

public enum RightRequest {
  /// Karta z ekranu zgody. `doing(name)` = zdanie wiersza agenta o tej nazwie we wcięciu (nil = nie wiadomo albo nazwa
  /// nie jest jednoznaczna); karta nie czyta niczego więcej o sesji.
  public static func make(_ r: MPAgentRequestState, model m: MultiplayerPaneModel, now: Double,
                          doing: (String) -> String? = { _ in nil }) -> RightRequestCard {
    let has = { (a: MPAction) in m.keys.contains { $0.action == a } }
    var out = RightRequestCard(id: r.id, name: "…", time: "", question: "", phase: .loading, answerFrom: nil, doing: nil, scope: [],
                               choices: [], canAllow: false, allowSoon: false, canDecline: false, noSession: false, status: nil,
                               statusTone: .tx2, sentence: r.sentence, sentenceTone: r.sentenceTone, canRetry: r.retry && has(.retry),
                               reason: r.reason, canStop: false, expires: nil, expiresTone: .dim)
    if r.saving { out.sentence = "Saving…"; out.sentenceTone = .dim }
    guard let c = r.card else { return out }
    let who = RightPeople.name(c.from.displayName)
    // Puste imię: login z Tailscale (nigdy „Someone”).
    out.name = who.isEmpty ? MultiplayerPane.clean(c.from.login) : who
    out.time = RightPeople.ago(c.deliveredAt, now: now)
    out.question = MultiplayerQuestionPane.cleanMultiline(c.quote)
    let sessions = r.answerers?.sessions ?? []
    let focused: String? = { if case let .session(s)? = r.focus { return s } else { return nil } }()
    out.choices = sessions.map { s in
      RightRequestChoice(sid: s.sid, name: MultiplayerPane.clean(s.name), project: MultiplayerPane.clean(s.project ?? ""),
                         state: s.idle == true ? "idle" : (s.idle == false ? "working" : "unknown"), selected: s.sid == focused)
    }
    switch MultiplayerAgentRequestPane.outcome(r, now: now) {
    case nil:
      out.phase = r.step == .reason ? .reason : .pending
      out.canDecline = has(.armDecline) || has(.sendDecline)
      let left = MultiplayerAgentRequestPane.remaining(r, now: now)
      out.expires = "expires \(MultiplayerPersonPane.left(left))"
      out.expiresTone = (left / 1000).rounded(.up) < 120 ? .amber : .dim
      if let a = r.answerers {
        out.noSession = a.sessions.isEmpty
        if let sid = focused, let s = a.sessions.first(where: { $0.sid == sid }) {
          out.answerFrom = MultiplayerPane.clean(s.name)
          out.doing = sentence(s, widget: doing(s.name))
          out.scope = (MultiplayerAgentRequestPane.pick(r)?.scope ?? []).map { MultiplayerPane.clean($0) }
        }
      }
      // Zgoda tylko wtedy, gdy ekran zgody ma ją w linii klawiszy dla wiersza sesji (nigdy Codex z karty).
      let allowStands = r.step == .card && focused != nil && has(.allowAgent)
      out.canAllow = allowStands && MultiplayerAgentRequestPane.armed(r, now: now) && !r.saving
      out.allowSoon = allowStands && !out.canAllow && !r.saving
      // Etap 2: agent, który odpowiada innym — „Allow” bez wyboru sesji; sesje zostają pod „More”.
      if let sa = c.superagent {
        out.agentProjects = sa.projects.map { MultiplayerPane.clean($0) }
        out.canAllowAgent = r.step == .card && has(.allowSuperagent) && !r.saving && sa.available
        out.agentReady = out.canAllowAgent && MultiplayerAgentRequestPane.agentArmed(r, now: now)
        out.agentLine = sa.available ? nil : MPSuperagentText.unavailable(sa.why)
        if sa.available { out.scope = (sa.scope ?? []).map { MultiplayerPane.clean($0) } }
      }
    case "answer-ready"?:
      out.phase = .held
      out.status = "Your agent’s answer · \(who) gets it when you send it"; out.statusTone = .tx2
      out.statusNote = c.answer.map { MultiplayerQuestionPane.cleanMultiline($0.text) }
      out.canStart = false
    case "allowed"? where c.executor?.kind == "superagent" && !r.stopping:
      let sa = c.superagent
      out.status = MPSuperagentText.stage(sa); out.statusTone = .tx2
      out.canStop = true
      switch sa?.stage {
      case "needs-person"?:
        out.phase = .proposal
        out.statusNote = sa?.proposal.map { MultiplayerPane.clean($0.summary) }
        out.canStart = c.startHash != nil && has(.startAgent) && !r.saving
      case "asks-owner"?:
        out.phase = r.step == .ownerReply ? .ownerReply : .ownerAsk
        out.statusNote = sa?.ownerAsk.map { MultiplayerPane.clean($0.text) }
        out.reply = r.reason
      default:
        out.phase = .answering
        if let p = sa?.projects, !p.isEmpty { out.statusNote = "Only reads · \(p.map { MultiplayerPane.clean($0) }.joined(separator: ", "))" }
      }
    case "allowed"?, "working"?:
      out.phase = .answering
      out.canStart = c.state == "allowed" && c.wait != nil && c.startHash != nil && has(.startAgent) && !r.saving
      out.startTitle = "Start a new agent instead"
      out.status = answering(c, stopping: r.stopping)
      out.statusTone = r.stopping ? .amber : .tx2
      out.canStop = !r.stopping
      if !r.stopping, c.state == "allowed", c.wait != nil, c.executor?.kind != "codex-task" { out.statusNote = MPExecWait.tries }
    case "answered"?:
      out.phase = .answered
      if c.withheld != nil { out.status = "Answer held back · \(who) won’t get it"; out.statusTone = .amber }
      else if c.answerReadAt != nil { out.status = "Answer sent"; out.statusTone = .tx2 }
      else { out.status = "Answer sent · waiting for \(who) to open it"; out.statusTone = .tx2 }
    case "declined"? where c.reason == "stopped" || c.reason == "stop-unconfirmed" || c.stop != nil:
      out.phase = .ended
      out.status = c.stop == "confirmed" ? "Stopped · nothing went back" : "Stop not confirmed · it may still be working"
      out.statusTone = c.stop == "confirmed" ? .dim : .amber
    case "declined"?:
      out.phase = .ended
      out.status = "Declined"; out.statusTone = .dim
    case "failed"?:
      out.phase = .ended
      out.status = MPSuperagentText.failed(c.reason)
        ?? sentenceCase(MultiplayerAgentRequestPane.failedText(c.reason, session: c.executor?.session)); out.statusTone = .red
    case "canceled"?:
      out.phase = .ended
      out.status = "\(who) took the request back"; out.statusTone = .dim
    case let s?:
      out.phase = .ended
      out.status = s == "expired" ? "Expired · nothing ran" : "Closed · nothing ran"; out.statusTone = .dim
    }
    return out
  }

  /// Zdanie, które wcięcie rysuje w wierszu agenta o tej nazwie: te same gałęzie co linia wcięcia (`WidgetLines`) na
  /// tym samym wierszu listy, czyli zgoda słowami, pracujący z postępem zadań albo workflowu jako tekst („2 of 4
  /// tasks”), a poza tym `lineSentence` (skończony, czekający z pytaniem, pracujący). Nazwa, która stoi przy więcej niż
  /// jednym otwartym agencie, nie daje zdania; karta bierze wtedy stan i projekt z listy usługi.
  public static func doing(_ name: String, agents: [WidgetAgent], now: Double? = nil) -> String? {
    let hits = agents.filter { !$0.closed && $0.name == name }
    guard hits.count == 1, let a = hits.first else { return nil }
    let row = WidgetList.row(a, pin: WidgetPin(), now: now, send: nil, other: false)
    var s = WidgetLines.lineSentence(a, row)
    switch row.card {
    case let .permission(p): s = WidgetPermissionText.collapsed(p)
    case let .working(_, frac, label) where row.state == .working:
      if let lb = label, let f = frac {
        let wf = WidgetModel.focusWorkflow(a, now: now)
        s = WidgetLineProgress(label: lb, fraction: f, name: wf.map { WidgetLineText.name($0.name) },
                               phases: wf?.currentPhase != nil).text
      }
    default: break
    }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }

  /// Zdanie o sesji: wiersz agenta we wcięciu, a bez niego stan i projekt z listy usługi.
  static func sentence(_ s: MultiplayerAnswerers.Session, widget: String?) -> String {
    if let w = widget.map({ MultiplayerPane.clean($0).trimmingCharacters(in: .whitespaces) }), !w.isEmpty { return w }
    let state = s.idle == true ? "Idle" : (s.idle == false ? "Working" : "State not known")
    let p = MultiplayerPane.clean(s.project ?? "")
    return p.isEmpty ? state : "\(state) · in \(p)"
  }

  /// Zdanie po zgodzie: kto odpowiada (sesja albo zadanie Codexa) i czy już pracuje.
  static func answering(_ c: MultiplayerInboxCard, stopping: Bool) -> String {
    let codex = c.executor?.kind == "codex-task"
    let who = codex ? "A Codex task" : (c.executor?.session.map { MultiplayerPane.clean($0) } ?? "Your session")
    if stopping { return "Stopping \(codex ? "the Codex task" : who)…" }
    // Po zgodzie usługa podaje blokadę sesji, która trzyma prompt (`wait.reason`): zdanie mówi, co ją trzyma.
    if c.state == "allowed", !codex, let w = c.wait {
      return MPExecWait.line(session: c.executor?.session.map { MultiplayerPane.clean($0) } ?? "your session", reason: w.reason)
    }
    return c.state == "working" ? "\(who) is answering" : "\(who) will answer when it is free"
  }

  static func sentenceCase(_ s: String) -> String {
    guard let f = s.first else { return s }
    return f.uppercased() + s.dropFirst()
  }
}

/// Co okno karty pytania pod wcięciem robi ze zdarzeniem (`MultiplayerPanel.questionKey` i `questionRun`).
public enum MPQuestionKey: Equatable, Sendable {
  /// Zdarzenie wzięte (przez ekran pytania albo połknięte bez skutku).
  case taken
  /// Zdarzenie nie dla karty (system robi swoje).
  case ignored
  /// Karta się zamyka (`esc` bez stojącego pytania).
  case close
}

extension MPKeyEvent {
  /// Zdarzenie z okna (`NSEvent.keyDown`): znak klawisza bez modyfikatorów, znaki, modyfikatory, powtórzenie.
  /// nil = zdarzenie bez znaku (np. sam klawisz modyfikatora).
  public static func window(ignoring: String?, characters: String?, command: Bool, shift: Bool, isRepeat: Bool) -> MPKeyEvent? {
    guard let c = ignoring?.first ?? characters?.first else { return nil }
    return from(key: c, characters: characters ?? "", command: command, shift: shift, isRepeat: isRepeat)
  }
}

/// Karta pod wcięciem otwarta kliknięciem (powiadomienie, sowa, wiersz), gdy Multiplayer na tym Macu nie działa
/// (wyłączony albo czeka na pęk kluczy): zamiast mignąć i zniknąć, stoi jedno zdanie i „Open Settings”. Nic od osoby
/// (treść, imię, przyciski zgody) nie jest wtedy rysowane.
public enum RightQuestionOff {
  public static let sentence = "Multiplayer is off on this Mac."
  public static let button = "Open Settings"

  public enum Next: Equatable, Sendable {
    /// Pytanie albo prośba stoi (albo czeka na pierwszy odczyt statusu).
    case stand
    /// Multiplayer nie działa: zdanie i „Open Settings”.
    case off
    /// Nic do pokazania (pytanie przestało czekać, `esc`, wyłączone przyjmowanie): karta się zamyka.
    case close
  }

  /// - Parameters:
  ///   - on: Multiplayer działa na tym Macu (dodatek, przełącznik i odczytany sejf).
  ///   - stands: panel ma pytanie, prośbę albo czeka na status.
  public static func next(on: Bool, stands: Bool) -> Next {
    guard on else { return .off }
    return stands ? .stand : .close
  }
}
