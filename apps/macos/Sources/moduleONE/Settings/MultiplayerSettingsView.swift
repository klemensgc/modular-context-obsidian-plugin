// Settings › Multiplayer w formie jednej kolumny 360 pt: czerń bez obrysu, promień 14, wnętrze 11/14/10/14,
// JetBrains Mono 12/17 (linia klawiszy 11/16), wiersz tytułu 22 pt ze stanem po prawej, wiersze klucz–wartość,
// wiersze Maków 22 pt ze znakiem maszyny, jedna linia klawiszy. Zero ramek w środku: jedyne wypełnienie to wiersz
// z fokusem (`#1C1B19`), jedyna kreska to obrys znaku maszyny (rysunek). Nigdy pasek akcentu z lewej.
// W oknie Ustawień kolumna jest treścią okna (`part`): wiersz tytułu przechodzi do wspólnego nagłówka z `esc`
// (zostaje tylko stan po prawej), wiersze idą do przewijanej treści, linia klawiszy na dół okna bez pozycji `esc`,
// które tylko wracają (robi to `esc` w nagłówku; okno klasyczne bez nagłówka zostawia je jako przyciski). Klawisze
// daje okno, nie fokus widoku.
// Widok niczego nie robi sam: klawisze przepisuje na `MPKeyEvent` (co z nimi zrobić, decyduje `MultiplayerPanel.key`),
// kliknięcia na `MPAction`/`MPFocus`; model z MOCore.
// W oknie Ustawień (okno klasyczne) treścią strony jest `MultiplayerClassicView`: część `.lines` rysuje całą stronę
// (stan, wiersze i przyciski w częściach), a części `.state` i `.keys` z `header: false` są puste. Kolumna 360 pt
// (`.whole`) zostaje dla samodzielnej powierzchni i dawnych uprzęży.
import AppKit
import MOCore
import SwiftUI

struct MultiplayerSettingsActions {
  var press: (MPStroke) -> Void = { _ in }
  var perform: (MPAction) -> Void = { _ in }
  var focus: (MPFocus) -> Void = { _ in }
  /// Zdarzenie klawiatury (`MultiplayerPanel.key`); wynik: czy panel je wziął.
  var key: (MPKeyEvent) -> Bool = { _ in false }
  /// `esc` z okna: true, gdy panel coś nim zrobił (zdjął zdanie, wyszedł z ekranu osoby); false = okno wraca do listy.
  var escape: (MPKeyEvent) -> Bool = { _ in false }
  /// Etap 5: „Invite” przy Macu z listy sieci (`MultiplayerPanel.inviteNearby`); drugi argument = konto Tailscale albo nil.
  var inviteNearby: (MPNearbyMac, String?) -> Void = { _, _ in }
  /// Etap 5: przełącznik „Let this Mac send prompts here” przy własnym Macu (`MultiplayerPanel.macPrompts`).
  var macPrompts: (String, Bool) -> Void = { _, _ in }

  /// `esc` z okna do panelu: panel bierze go, gdy coś nim zmienia (zdanie stanu, ekran osoby, uzbrojony gest); na
  /// pierwszym ekranie bez zmiany false i okno wraca do listy. Wspólne dla kontrolera okna i uprzęży.
  static func escape(_ p: MultiplayerPanel, _ e: MPKeyEvent) -> Bool {
    let before = p.model
    let root = !before.title.contains(" › ")
    _ = p.key(e)
    return p.model != before || !root
  }
}

/// Wymiary i barwy formy 360 pt: wartości z `WindowTokens` i `SurfaceTokens` (MOCore); własne są tylko wcięcie wiersza
/// pod wierszem osoby i kropka bezczynnej sesji.
enum MPSurface {
  static let width = WindowTokens.column
  static let radius = WindowTokens.radius
  static let padTop = SurfaceTokens.padTop, padSide = WindowTokens.insetSide, padBottom = WindowTokens.insetBottom
  static let titleRow = WindowTokens.rowHeight
  static let line = WindowTokens.bodyLeading
  static let keysRow = WindowTokens.keyLineHeight
  static let signCol = SurfaceTokens.signColumn
  static let keyCol = SurfaceTokens.keyColumn
  static let subIndent: CGFloat = 30
  /// Kolumna etykiety wiersza pod wierszem osoby (12 znaków) i krótkiej etykiety `old` / `new`.
  static let labelCol = SurfaceTokens.labelCol
  static let labelColShort = SurfaceTokens.labelColShort

  static let bg = Color.black
  static let focusFill = WindowTokens.focusFill.color
  static let tx = SurfaceTokens.text.color
  static let tx2 = SurfaceTokens.value.color
  static let dim = SurfaceTokens.muted.color
  static let copper = SurfaceTokens.working.color
  static let amber = SurfaceTokens.waiting.color
  static let red = SurfaceTokens.failed.color
  /// Wyłącznie kropka agenta, który skończył.
  static let green = SurfaceTokens.dot(.done).color
  /// Kropka bezczynnej sesji (ta sama barwa co bezczynny agent we wcięciu).
  static let idleDot = SurfaceTokens.dot(.idle).color
  static let markLine = SurfaceTokens.macSignLine.color

  static func hex(_ v: UInt32) -> Color {
    Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
  }

  static func color(_ t: MPTone) -> Color {
    switch t {
    case .tx: return tx
    case .tx2: return tx2
    case .dim: return dim
    case .amber: return amber
    case .red: return red
    case .copper: return copper
    }
  }

  private static let hasJetBrains = NSFontManager.shared.availableFontFamilies.contains("JetBrains Mono")
  /// JetBrains Mono (12 pt treść, 11 pt linia klawiszy) albo SF Mono.
  static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    hasJetBrains ? .custom("JetBrains Mono", size: size).weight(weight) : .system(size: size, weight: weight, design: .monospaced)
  }
}

struct MultiplayerSettingsView: View {
  /// Część kolumny: cała (samodzielna powierzchnia) albo część okna Ustawień.
  enum Part { case whole, lines, keys, state }

  let model: MultiplayerPaneModel
  var actions = MultiplayerSettingsActions()
  var part: Part = .whole
  /// Okno rysuje nagłówek z klikalnym `esc` (kolumna); okno klasyczne go nie ma, więc pozycje `esc` zostają w linii.
  var header = true
  @FocusState private var keyboard: Bool

  var body: some View {
    switch part {
    case .whole: whole
    case .lines: MultiplayerClassicView(model: model, actions: actions)
    case .keys: if header { keysLine } else { EmptyView() }
    case .state: EmptyView()
    }
  }

  /// Pozycja linii klawiszy, którą w oknie zastępuje `esc` w nagłówku (samo wyjście albo zdjęcie zdania).
  static func headerEsc(_ k: MPKey) -> Bool { k.stroke == .esc && ["", "back", "close"].contains(k.word) }

  private func shown(_ keys: [MPKey]) -> [MPKey] { Self.shown(keys, part: part, header: header) }

  /// Pozycje linii klawiszy do narysowania: wyjścia `esc` znikają tylko tam, gdzie zastępuje je `esc` w nagłówku.
  static func shown(_ keys: [MPKey], part: Part, header: Bool) -> [MPKey] {
    part == .keys && header ? keys.filter { !headerEsc($0) } : keys
  }

  private var whole: some View {
    VStack(alignment: .leading, spacing: 0) {
      titleRow
      ForEach(Array(model.lines.enumerated()), id: \.offset) { _, l in line(l) }
      keysLine.padding(.top, WindowTokens.keyLineTop)
    }
    .padding(.top, MPSurface.padTop)
    .padding(.horizontal, MPSurface.padSide)
    .padding(.bottom, MPSurface.padBottom)
    .frame(width: MPSurface.width, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: MPSurface.radius, style: .continuous).fill(MPSurface.bg))
    .shadow(color: .black.opacity(WindowTokens.shadowAlpha), radius: WindowTokens.shadowBlur / 2, y: WindowTokens.shadowY)
    .focusable()
    .focusEffectDisabled()
    .focused($keyboard)
    .onAppear { keyboard = true }
    .onKeyPress(phases: [.down, .repeat]) { k in actions.key(Self.event(k)) ? .handled : .ignored }
    // `⌘.` AppKit zamienia w `cancelOperation:` (jak esc), zanim dojdzie do `onKeyPress`: tu wraca do panelu jako `⌘.`.
    // Esc idzie drogą `onKeyPress`, więc tu przechodzi wyłącznie zdarzenie z `⌘` i kropką.
    .onExitCommand { if let e = Self.cancelEvent(NSApp.currentEvent) { _ = actions.key(e) } }
  }

  // MARK: klawiatura

  /// `cancelOperation:` z `⌘.` jako zdarzenie panelu (nil = esc albo inne źródło).
  static func cancelEvent(_ e: NSEvent?) -> MPKeyEvent? {
    guard let e, e.type == .keyDown, e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "." else { return nil }
    return MPKeyEvent.from(key: ".", characters: ".", command: true, isRepeat: e.isARepeat)
  }

  /// `KeyPress` jako zdarzenie panelu; co z nim zrobić, decyduje `MultiplayerPanel.key` (MOCore, z testami).
  static func event(_ k: KeyPress) -> MPKeyEvent {
    MPKeyEvent.from(key: k.key.character, characters: k.characters, command: k.modifiers.contains(.command),
                    shift: k.modifiers.contains(.shift), isRepeat: k.phase == .repeat)
  }

  // MARK: wiersze

  private var titleRow: some View {
    HStack(spacing: 6) {
      titleText(model.title).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 10)
      stateCluster
    }
    .frame(height: MPSurface.titleRow)
    .contentShape(Rectangle())
    .onTapGesture { tapTitle(.title) }
  }

  /// Stan po prawej w wierszu tytułu (kropka, stan, hamulec); klik w stan robi to samo co klik w wiersz tytułu.
  private var stateCluster: some View {
    HStack(spacing: 0) {
      HStack(spacing: 6) {
        if model.stateDot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
        if model.stateWhole {
          Text(model.state).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(model.stateTone)).lineLimit(1)
        } else {
          stateText(model.state, tone: model.stateTone)
        }
      }
      .layoutPriority(1)
      if let b = model.brake { brakeButton(b).padding(.leading, 10) }
    }
  }

  /// Hamulec za stanem: mała ikona stopu (kwadrat 8 × 8 pt, promień 2) w polu trafienia 22 × 22 pt, bez napisu;
  /// nieczynny przygaszony. Zatrzymanie obniża zaufanie, więc nie pyta o potwierdzenie.
  private func brakeButton(_ b: MPBrake) -> some View {
    Button {
      if b.enabled { actions.perform(b.action) }
    } label: {
      RoundedRectangle(cornerRadius: 2, style: .continuous)
        .fill(b.enabled ? MPSurface.tx : MPSurface.dim)
        .frame(width: 8, height: 8)
        .frame(width: 22, height: 22)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!b.enabled)
    .help(b.help)
    .accessibilityLabel(b.help)
    .padding(.trailing, -7)
  }

  /// Droga ekranu (`Multiplayer › Nora`): nazwy 600 `tx`, znak `›` 400 `dim`.
  private func titleText(_ t: String) -> Text {
    let parts = t.components(separatedBy: " › ")
    var out = Text("")
    for (i, p) in parts.enumerated() {
      if i > 0 { out = out + Text(" › ").font(MPSurface.mono(12)).foregroundColor(MPSurface.dim) }
      out = out + Text(p).font(MPSurface.mono(12, .semibold)).foregroundColor(MPSurface.tx)
    }
    return out
  }

  /// Stan: pierwsze słowo `tx2`, reszta w kolorze stanu (`experimental · off`, `on · listening`).
  private func stateText(_ s: String, tone: MPTone) -> some View {
    let parts = s.components(separatedBy: " · ")
    let head = parts.first ?? ""
    let rest = parts.dropFirst().joined(separator: " · ")
    return (Text(head).foregroundColor(MPSurface.tx2)
      + Text(rest.isEmpty ? "" : " · ").foregroundColor(MPSurface.dim)
      + Text(rest).foregroundColor(MPSurface.color(tone)))
      .font(MPSurface.mono(12)).lineLimit(1)
  }

  /// Klik w wiersz z przełącznikiem: pierwszy klik stawia fokus, drugi robi to, co spacja.
  private func tapTitle(_ f: MPFocus) {
    if model.focus == f, model.keys.first?.stroke == .space { actions.press(.space) } else { actions.focus(f) }
  }

  @ViewBuilder private func line(_ l: MPLine) -> some View {
    switch l {
    case let .kv(key, value, strong):
      HStack(spacing: 0) {
        Spacer().frame(width: MPSurface.signCol)
        Text(key).foregroundStyle(MPSurface.dim).frame(width: MPSurface.keyCol, alignment: .leading)
        Text(value).fontWeight(strong ? .semibold : .regular).foregroundStyle(strong ? MPSurface.tx : MPSurface.tx2)
          .lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
      }
      .font(MPSurface.mono(12)).frame(height: MPSurface.line)
    case let .text(t, tone):
      HStack(spacing: 0) {
        Spacer().frame(width: MPSurface.signCol)
        Text(t).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(tone)).lineLimit(1)
        Spacer(minLength: 0)
      }
      .frame(height: MPSurface.line)
    case let .command(c):
      HStack(alignment: .top, spacing: 0) {
        Text("$").foregroundStyle(MPSurface.dim).frame(width: MPSurface.signCol, alignment: .leading)
        // Łamanie na spacji przed adresem (nigdy w środku adresu).
        Text(c.count > 44 ? c.replacingOccurrences(of: " http://", with: "\nhttp://") : c)
          .foregroundStyle(MPSurface.tx2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        Spacer(minLength: 0)
      }
      .font(MPSurface.mono(12)).lineSpacing(17 - 14.5)
    case .gap:
      Spacer().frame(height: 6)
    case let .title(t, right, tone, focus):
      HStack(spacing: 6) {
        Text(t).font(MPSurface.mono(12, .semibold)).foregroundStyle(MPSurface.tx)
        Spacer(minLength: 10)
        Text(right).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(tone)).lineLimit(1)
      }
      .frame(height: MPSurface.titleRow)
      .padding(.top, 12)
      .contentShape(Rectangle())
      .onTapGesture { if let focus { tapTitle(focus) } }
    case let .mac(r):
      HStack(spacing: 8) {
        MachineMark(label: String(r.name.prefix(1)).uppercased(), dimmed: r.dimmed)
          .frame(width: 22, height: 18)
        Text(r.name).font(MPSurface.mono(12, .semibold)).foregroundStyle(r.dimmed ? MPSurface.dim : MPSurface.tx)
        Text(r.host).font(MPSurface.mono(12)).foregroundStyle(MPSurface.dim).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
        Spacer(minLength: 6)
        Text(r.state).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(r.tone)).lineLimit(1)
      }
      .frame(height: MPSurface.titleRow)
      .background(
        RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
          .fill(r.focused ? MPSurface.focusFill : Color.clear)
          .padding(.horizontal, -WindowTokens.focusOutset))
      .settingsFocus(r.focused)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.mac(r.peerId)) }
    case let .sub(t, right, tone, strong):
      HStack(spacing: 6) {
        Text(t).font(MPSurface.mono(12, strong ? .semibold : .regular)).foregroundStyle(MPSurface.color(tone)).lineLimit(1)
        Spacer(minLength: right == nil ? 0 : 6)
        if let right {
          Text(right).font(MPSurface.mono(12)).foregroundStyle(right == "on" ? MPSurface.tx : MPSurface.dim)
        }
      }
      .padding(.leading, MPSurface.subIndent)
      .frame(height: MPSurface.line)
    case let .field(text, focused):
      inputRow(text, placeholder: MultiplayerPane.placeholder, focused: focused, focus: .field)
    case let .input(text, placeholder, focused, focus):
      inputRow(text, placeholder: placeholder, focused: focused, focus: focus)
    case let .person(r):
      personRow(r)
    case let .labeled(label, value, right, tone, strong, struck):
      let short = label == "old" || label == "new"
      HStack(spacing: 0) {
        Text(label).foregroundStyle(MPSurface.dim)
          .frame(width: short ? MPSurface.labelColShort : MPSurface.labelCol, alignment: .leading)
        Text(value).fontWeight(strong ? .semibold : .regular).foregroundStyle(MPSurface.color(tone))
          .strikethrough(struck, color: MPSurface.dim).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: right == nil ? 0 : 6)
        if let right { Text(right).foregroundStyle(MPSurface.dim).lineLimit(1) }
      }
      .font(MPSurface.mono(12))
      .padding(.leading, MPSurface.subIndent)
      .frame(height: MPSurface.line)
    case let .shield(t):
      HStack(spacing: 0) {
        Image(systemName: "checkmark.shield").font(.system(size: 9.5, weight: .regular)).foregroundStyle(MPSurface.tx2)
          .frame(width: MPSurface.signCol, alignment: .leading)
        Text(t).font(MPSurface.mono(12)).foregroundStyle(MPSurface.tx2).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .frame(height: MPSurface.line)
    case let .quote(t, done):
      signedBlock("?", t, signTone: done ? MPSurface.dim : MPSurface.amber, signWeight: .bold,
                  tone: done ? MPSurface.tx2 : MPSurface.tx, maxLines: 9)
    case let .signed(sign, t, signTone, tone):
      signedBlock(sign, t, signTone: MPSurface.color(signTone), signWeight: .regular, tone: MPSurface.color(tone), maxLines: 9)
    case let .answerField(t, placeholder, focused):
      HStack(alignment: .top, spacing: 0) {
        Text("›").font(MPSurface.mono(12, .semibold)).foregroundStyle(focused ? MPSurface.copper : MPSurface.dim)
          .frame(width: MPSurface.signCol, alignment: .leading)
        Group {
          if t.isEmpty {
            (Text(focused ? "█" : "").foregroundColor(MPSurface.tx) + Text(placeholder).foregroundColor(MPSurface.dim)).lineLimit(1)
          } else {
            // Pole rośnie z treścią; widać najwyżej 6 ostatnich wierszy.
            (Text(Self.tail(t, lines: 6)).foregroundColor(MPSurface.tx) + Text(focused ? "█" : "").foregroundColor(MPSurface.tx))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .font(MPSurface.mono(12)).lineSpacing(17 - 14.5)
        Spacer(minLength: 0)
      }
      .frame(minHeight: MPSurface.line)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.question) }
    case let .asked(r):
      askedRow(r)
    case let .draft(t, placeholder, focused, cursor, marks, markTone):
      HStack(alignment: .top, spacing: 0) {
        Text("›").font(MPSurface.mono(12, .semibold)).foregroundStyle(focused ? MPSurface.copper : MPSurface.dim)
          .frame(width: MPSurface.signCol, alignment: .leading)
        Group {
          if t.isEmpty {
            (Text(cursor ? "█" : "").foregroundColor(MPSurface.tx) + Text(placeholder).foregroundColor(MPSurface.dim)).lineLimit(1)
          } else if Self.rowCount(t) > 6 {
            // Pole rośnie z treścią; widać najwyżej 6 ostatnich wierszy (podkreślenia tylko przy całym tekście).
            (Text(Self.tail(t, lines: 6)).foregroundColor(MPSurface.tx) + Text(cursor ? "█" : "").foregroundColor(MPSurface.tx))
              .fixedSize(horizontal: false, vertical: true)
          } else {
            (Self.marked(t, marks, tone: MPSurface.color(markTone), redText: markTone == .red)
              + Text(cursor ? "█" : "").foregroundColor(MPSurface.tx))
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .font(MPSurface.mono(12)).lineSpacing(17 - 14.5)
        Spacer(minLength: 0)
      }
      .frame(minHeight: MPSurface.line)
      .contentShape(Rectangle())
      .onTapGesture { actions.focus(.askField) }
    case let .answerer(r):
      answererRow(r)
    case let .choice(r):
      choiceRow(r)
    case let .valueRow(t, value, detail):
      // `answer goes to`: 28 pt od krawędzi czerni (kolumna znaku), wartość dosunięta do prawej.
      HStack(spacing: 6) {
        Text(t).foregroundStyle(MPSurface.tx2).lineLimit(1)
        Spacer(minLength: 6)
        Text(value).foregroundStyle(MPSurface.tx).lineLimit(1).truncationMode(.tail).layoutPriority(1)
        // Projekt sesji: osobna przygaszona etykieta przy tytule (ustępuje miejsca tytułowi).
        if let detail { Text(verbatim: detail).foregroundStyle(MPSurface.dim).lineLimit(1).truncationMode(.tail) }
      }
      .font(MPSurface.mono(12))
      .padding(.leading, MPSurface.signCol)
      .frame(height: MPSurface.line)
    case let .address(key, value):
      addressRow(key, value)
    case let .action(t, key, action):
      // Gest jako wiersz: klik robi to samo co klawisz po prawej (uzbrojenie albo zatwierdzenie, nigdy oba naraz).
      Button { actions.perform(action) } label: {
        HStack(spacing: 6) {
          Text(verbatim: t).font(MPSurface.mono(12, .semibold)).foregroundStyle(MPSurface.tx).lineLimit(1)
          Spacer(minLength: 6)
          Text(verbatim: key).font(MPSurface.mono(11, .medium)).foregroundStyle(MPSurface.dim).lineLimit(1)
        }
        .padding(.leading, MPSurface.subIndent)
        .frame(height: MPSurface.line)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(t)
      .accessibilityLabel(t)
    case let .warning(t):
      HStack(spacing: 6) {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 10, weight: .semibold)).foregroundStyle(MPSurface.amber)
          .frame(width: 11, height: 11)
        Text(t).font(MPSurface.mono(12)).foregroundStyle(MPSurface.amber).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .padding(.leading, MPSurface.subIndent)
      .frame(height: MPSurface.line)
    }
  }

  /// Adres do przeniesienia na drugiego Maca: cały, z portem, w wierszach łamanych za kropką (bez wielokropka),
  /// `copy` po prawej w pierwszym wierszu. Szerokość kolumny z wymiarów formy i szerokości znaku kroju 12 pt.
  private func addressRow(_ key: String, _ value: String) -> some View {
    let copy = "copy"
    let room = MPSurface.width - 2 * MPSurface.padSide - MPSurface.signCol - MPSurface.keyCol - 6
    let cols = Int((room / SurfaceTokens.charWidth).rounded(.down)) - copy.count
    return HStack(alignment: .top, spacing: 0) {
      Spacer().frame(width: MPSurface.signCol)
      Text(key).foregroundStyle(MPSurface.dim).frame(width: MPSurface.keyCol, height: MPSurface.line, alignment: .leading)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(MultiplayerPane.addressRows(value, cols: cols).enumerated()), id: \.offset) { _, r in
          Text(verbatim: r).foregroundStyle(MPSurface.tx2).lineLimit(1).fixedSize().frame(height: MPSurface.line, alignment: .leading)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(value)
      Spacer(minLength: 6)
      Button { actions.perform(.copyAddress) } label: {
        Text(verbatim: copy).fontWeight(.medium).foregroundStyle(MPSurface.tx).frame(height: MPSurface.line).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Copy the full address with its port")
      .accessibilityLabel("Copy address")
    }
    .font(MPSurface.mono(12))
  }

  /// Tekst pola z podkreślonymi fragmentami (wartości zamaskowane przez usługę); przy silnym sekrecie też czerwone.
  static func marked(_ t: String, _ marks: [MPSpan], tone: Color, redText: Bool) -> Text {
    var a = AttributedString(t)
    a.foregroundColor = MPSurface.tx
    let n = t.count
    for m in marks where m.start >= 0 && m.length > 0 && m.start + m.length <= n {
      let lo = a.characters.index(a.startIndex, offsetBy: m.start)
      let hi = a.characters.index(lo, offsetBy: m.length)
      a[lo..<hi].underlineStyle = Text.LineStyle(pattern: .solid, color: tone)
      if redText { a[lo..<hi].foregroundColor = tone }
    }
    return Text(a)
  }

  /// Wiersz wysłanego pytania: znak `›` (`dim`), pytanie (z fokusem całe, zawijane w miejscu), stan po prawej z miedzianą
  /// kropką, gdy coś trwa.
  private func askedRow(_ r: MPAskedRow) -> some View {
    HStack(alignment: .top, spacing: 0) {
      Text("›").foregroundStyle(MPSurface.dim).frame(width: MPSurface.signCol, alignment: .leading)
      Text(r.text).foregroundStyle(r.quiet ? MPSurface.tx2 : MPSurface.tx).lineSpacing(17 - 14.5)
        .lineLimit(r.focused ? nil : 1).truncationMode(.tail)
        .fixedSize(horizontal: false, vertical: r.focused)
        .layoutPriority(-1)
      Spacer(minLength: 8)
      HStack(spacing: 6) {
        if r.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
        (Text(r.word).foregroundColor(MPSurface.color(r.wordTone))
          + Text(r.rest.map { " · \($0)" } ?? "").foregroundColor(MPSurface.tx2)).lineLimit(1)
      }
      .frame(height: MPSurface.line)
      .fixedSize()
    }
    .font(MPSurface.mono(12))
    .padding(.vertical, (MPSurface.titleRow - MPSurface.line) / 2)
    .frame(minHeight: MPSurface.titleRow)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(r.focused ? MPSurface.focusFill : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
    .settingsFocus(r.focused)
    .padding(.bottom, r.focused ? 3 : 0)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(.asked(r.id)) }
  }

  /// Ostatnie `lines` wierszy tekstu (łamanie na 44 znakach kolumny, jak w makiecie).
  static func tail(_ t: String, lines: Int) -> String {
    var rows: [String] = []
    for para in t.split(separator: "\n", omittingEmptySubsequences: false) {
      var p = Substring(para)
      if p.isEmpty { rows.append(""); continue }
      while !p.isEmpty { rows.append(String(p.prefix(44))); p = p.dropFirst(44) }
    }
    return rows.count <= lines ? t : rows.suffix(lines).joined(separator: "\n")
  }

  /// Wiersz treści ze znakiem w kolumnie znaku, zawijany; ponad `maxLines` wierszy przewija się, dół zanika na 16 pt.
  @ViewBuilder private func signedBlock(_ sign: String, _ t: String, signTone: Color, signWeight: Font.Weight, tone: Color,
                                        maxLines: Int) -> some View {
    let body = HStack(alignment: .top, spacing: 0) {
      Text(sign).font(MPSurface.mono(12, signWeight)).foregroundStyle(signTone).frame(width: MPSurface.signCol, alignment: .leading)
      Text(t).font(MPSurface.mono(12)).foregroundStyle(tone).lineSpacing(17 - 14.5)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      Spacer(minLength: 0)
    }
    // Wiersz jednolinijkowy ma wysokość linii 17 pt, jak wiersz treści obok (kroki z numerem w kolumnie znaku).
    .frame(minHeight: MPSurface.line)
    if Self.rowCount(t) > maxLines {
      ScrollView(.vertical, showsIndicators: false) { body }
        .frame(height: CGFloat(maxLines) * MPSurface.line)
        .mask(VStack(spacing: 0) {
          Rectangle()
          LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 16)
        })
    } else {
      body
    }
  }

  /// Liczba wierszy tekstu w kolumnie 44 znaków (szacunek do decyzji o przewijaniu).
  static func rowCount(_ t: String) -> Int {
    t.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { $0 + max(1, Int((Double($1.count) / 44).rounded(.up))) }
  }

  /// Pole tekstu ze znakiem `›` (miedź przy fokusie), kursor blokowy, tekst zastępczy.
  private func inputRow(_ text: String, placeholder: String, focused: Bool, focus: MPFocus) -> some View {
    HStack(spacing: 0) {
      Text("›").foregroundStyle(focused ? MPSurface.copper : MPSurface.dim).frame(width: MPSurface.signCol, alignment: .leading)
      if text.isEmpty && !focused {
        Text(placeholder).foregroundStyle(MPSurface.dim).lineLimit(1)
      } else {
        Text(text).foregroundStyle(MPSurface.tx).lineLimit(1).truncationMode(.head)
        if focused { Rectangle().fill(MPSurface.tx).frame(width: 7, height: 14) }
        if text.isEmpty { Text(" " + placeholder).foregroundStyle(MPSurface.dim).lineLimit(1) }
      }
      Spacer(minLength: 0)
    }
    .font(MPSurface.mono(12))
    .frame(height: MPSurface.titleRow)
    .settingsFocus(focused)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(focus) }
  }

  /// Wiersz osoby: rzeźbiona głowa 22 × 18 pt w miejscu znaku Maca, imię, login (przed parą adres), stan po prawej.
  private func personRow(_ r: MPPersonRow) -> some View {
    HStack(spacing: 8) {
      PersonHead(head: r.head).frame(width: 22, height: 18)
      HStack(spacing: 0) {
        Text(r.name).font(MPSurface.mono(12, r.nameQuiet ? .medium : .semibold))
          .foregroundStyle(r.dimmed || r.nameQuiet ? (r.dimmed ? MPSurface.dim : MPSurface.tx2) : MPSurface.tx)
          .lineLimit(1).truncationMode(.tail)
        if r.editing { Rectangle().fill(MPSurface.tx).frame(width: 7, height: 14) }
      }
      .layoutPriority(1)
      Text(r.detail).font(MPSurface.mono(12)).foregroundStyle(MPSurface.dim).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
      Spacer(minLength: 6)
      HStack(spacing: 6) {
        if r.dot { Circle().fill(MPSurface.copper).frame(width: 6, height: 6) }
        Text(r.state).font(MPSurface.mono(12)).foregroundStyle(MPSurface.color(r.tone)).lineLimit(1)
      }
      .layoutPriority(2)
    }
    .frame(height: MPSurface.titleRow)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(r.focused ? MPSurface.focusFill : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
    .settingsFocus(r.focused)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(r.peerId.isEmpty ? .personName : .person(r.peerId)) }
  }

  /// Wiersz listy „who answers”: kropka stanu sesji (bezczynna, pracuje, skończyła: zielona) albo `+` nowego zadania
  /// Codexa w kolumnie 6 pt, nazwa, projekt (ucinany), stan po prawej.
  private func answererRow(_ r: MPAnswererRow) -> some View {
    HStack(spacing: 8) {
      Group {
        switch r.sign {
        case let .dot(d):
          Circle().fill(d == .done ? MPSurface.green : (d == .working ? MPSurface.copper : MPSurface.idleDot)).frame(width: 6, height: 6)
        case .plus:
          Text("+").font(MPSurface.mono(12, .medium)).foregroundStyle(r.dimmed ? MPSurface.dim : MPSurface.tx2).fixedSize()
        }
      }
      .frame(width: 6)
      Text(r.name).font(MPSurface.mono(12, r.dimmed ? .medium : .semibold)).foregroundStyle(r.dimmed ? MPSurface.dim : MPSurface.tx)
        .lineLimit(1).layoutPriority(1)
      Text(r.detail).font(MPSurface.mono(12)).foregroundStyle(MPSurface.dim).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
      Spacer(minLength: 6)
      Text(r.state).font(MPSurface.mono(12)).foregroundStyle(r.dimmed ? MPSurface.dim : MPSurface.color(r.stateTone)).lineLimit(1)
        .layoutPriority(2)
    }
    .frame(height: MPSurface.titleRow)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(r.focused ? MPSurface.focusFill : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
    .settingsFocus(r.focused)
    .contentShape(Rectangle())
    .onTapGesture { actions.focus(.answerer(r.id)) }
  }

  /// Wiersz wyboru. Z etykietą: wiersz z wartością pod wierszem Codexa (17 pt, wcięty 14 pt, etykieta w kolumnie
  /// 86 pt). Bez etykiety: wiersz kroku `project?` / `access?` (22 pt). Pierwszy klik stawia fokus, drugi robi to, co
  /// pierwsza pozycja linii klawiszy (zmiana, wybór), nigdy pozycję `⌘↵`: zapis plików tylko klikiem w pozycję linii
  /// klawiszy albo `⌘↵` (`MultiplayerPaneModel.rowTapAction`).
  private func choiceRow(_ r: MPChoiceRow) -> some View {
    let focus: MPFocus = r.label == nil ? .choice(r.id) : (r.id == "project" ? .codexProject : .codexAccess)
    return HStack(spacing: 0) {
      if let label = r.label {
        Text(label).foregroundStyle(MPSurface.dim).frame(width: MPSurface.labelCol, alignment: .leading)
        Text(r.value).foregroundStyle(r.focused && r.tone != .amber ? MPSurface.tx : MPSurface.color(r.tone)).lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 0)
      } else {
        Text(r.name).foregroundStyle(r.focused && r.tone != .amber ? MPSurface.tx : MPSurface.color(r.tone)).lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 6)
        Text(r.value).foregroundStyle(r.focused ? MPSurface.tx2 : MPSurface.dim).lineLimit(1)
      }
    }
    .font(MPSurface.mono(12))
    .padding(.leading, MPSurface.signCol)
    .frame(height: r.label == nil ? MPSurface.titleRow : MPSurface.line)
    .background(
      RoundedRectangle(cornerRadius: WindowTokens.focusRadius, style: .continuous)
        .fill(r.focused ? MPSurface.focusFill : Color.clear)
        .padding(.horizontal, -WindowTokens.focusOutset))
    .settingsFocus(r.focused)
    .contentShape(Rectangle())
    .onTapGesture {
      if r.focused { if let a = model.rowTapAction { actions.perform(a) } } else { actions.focus(focus) }
    }
  }

  // MARK: linia klawiszy

  @ViewBuilder private var keysLine: some View {
    HStack(spacing: 16) {
      if let s = model.sentence {
        // Obok zdania: `retry` i wycofania wiersza (`decline`, `remove`, `cancel invite`) jako przyciski, a gdy ich
        // nie ma, `esc` (`MultiplayerPaneModel.visibleKeys`). Przyciski nie ustępują: przy braku miejsca ucina się
        // zdanie, nie pozycja. Pozostałe klawisze działają dalej.
        let beside = shown(model.visibleKeys)
        HStack(spacing: 0) {
          Text(s.text).foregroundStyle(MPSurface.color(s.tone)).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
          Spacer(minLength: beside.isEmpty ? 0 : 16)
          HStack(spacing: 16) {
            ForEach(Array(beside.enumerated()), id: \.offset) { _, k in keyItem(k) }
          }
          .fixedSize()
        }
      } else {
        ForEach(Array(shown(model.keys).filter { !$0.side }.enumerated()), id: \.offset) { _, k in keyItem(k) }
        Spacer(minLength: 0)
        ForEach(Array(shown(model.keys).filter(\.side).enumerated()), id: \.offset) { _, k in keyItem(k) }
        if let side = model.side {
          Text(side.text).foregroundStyle(MPSurface.color(side.tone)).lineLimit(1).fixedSize()
        }
      }
    }
    .font(MPSurface.mono(11))
    .frame(height: MPSurface.keysRow)
  }

  private func keyItem(_ k: MPKey) -> some View {
    Button {
      if k.stroke == .esc { actions.press(.esc) } else { actions.perform(k.action) }
    } label: {
      HStack(spacing: 6) {
        Text(k.label).fontWeight(.medium).foregroundStyle(MPSurface.tx)
        if !k.word.isEmpty { Text(k.word).foregroundStyle(MPSurface.tx2) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(k.word.isEmpty ? k.label : k.word)
    .accessibilityLabel(k.word.isEmpty ? k.label : k.word)
  }
}

/// Znak maszyny w wierszu listy (22 × 18 pt): obrys Maca mini 18,7 × 10,6 pt z etykietą 9 pt; to rysunek, nie ramka.
struct MachineMark: View {
  let label: String
  var dimmed = false

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 3.3, style: .continuous)
        .stroke(MPSurface.markLine, lineWidth: 1.25)
        .frame(width: 18.7, height: 10.6)
      Text(label).font(MPSurface.mono(9, .bold)).foregroundStyle(MPSurface.tx)
    }
    .opacity(dimmed ? 0.45 : 1)
  }
}
