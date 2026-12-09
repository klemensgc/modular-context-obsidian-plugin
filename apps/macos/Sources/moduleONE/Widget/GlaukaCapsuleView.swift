// Kapsuła rozmowy z Glauką (R3 W2, G1; wzór: kapsuła z dwoma przyciskami, ołówek i fala):
// ciemna pigułka z dwoma przyciskami — ołówek (pisanie) i fala (głos), rozdzielone cienką kreską jak u ChatGPT.
// Ołówek zamienia kapsułę w pole tekstowe (Enter wysyła, Esc zamyka), fala nagrywa (klik zaczyna, drugi klik kończy
// i wysyła; w trakcie fala rysuje poziom głosu). Nad kapsułą dymek: wiadomość właściciela, odpowiedź Glauki
// (≤ 500 znaków) i propozycje — nad każdą pigułką widać dokładnie, co zrobi klik (odbiorcy i treść każdej wiadomości
// planu, cel auto); jedna pigułka „Send to X and Y” na plan — wykonywane wyłącznie po kliknięciu.
// Stan i efekty: `GlaukaConversation` (MOCore). Etykiety po angielsku.
// Kierunek A (WP-MINIMAL-A §8.1, D4): kapsuła OBOK sowy, nie pod nią — wybór ołówek | fala 76 × 32 pt (dwa pola 38 pt,
// kreska 1 pt), pole tekstu i pole celu 304 × 38 pt (narożnik 14 pt, runda 3) w tym samym miejscu; dymek rozmowy stoi pod sową (`GlaukaPetRoot`).
import AppKit
import MOCore
import SwiftUI

enum GlaukaCapsuleStyle {
  /// Runda 3 (poprawka 6): kolor dymka #0F0F0F bez przezroczystości, obrys bieli 14 %.
  static let fill = Color(.sRGB, red: 15 / 255, green: 15 / 255, blue: 15 / 255, opacity: 1)
  static let stroke = Color.white.opacity(0.14)
  /// Runda 3 (poprawka 7): pigułka 36 pt (segmenty 28 pt + wnętrze 4 pt), pole 304 × 38 pt z narożnikiem 14 pt.
  static let height: CGFloat = 36
  static let button: CGFloat = 38
  static let fieldWidth: CGFloat = 304
  static let fieldHeight: CGFloat = 38
  static let fieldCorner: CGFloat = 14
  /// Fala pola: sześć kresek 2 pt, odstęp 2 pt, do 16 pt.
  static let waveBars = 6
  static var waveWidth: CGFloat { CGFloat(waveBars) * 2 + CGFloat(waveBars - 1) * 2 }
  /// Wybór ołówek | fala: dwa pola 38 pt (kreska 1 pt nakładką) = 76 pt.
  static var choiceWidth: CGFloat { 2 * button }
  /// Początek tekstu w polu „mów albo pisz”: margines 12 + fala 22 + odstęp 6 (linia podpowiedzi równa do tego, Z11e).
  static var textInset: CGFloat { 12 + waveWidth + 6 }
  /// Tło i obrys kapsuły jednym konturem (szlif Z9): `Capsule()` daje pionowe kreski przy rysowaniu poza ekranem.
  static func shape(_ height: CGFloat = height) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: height / 2, style: .circular)
  }
  /// Kontur pola „mów albo pisz” (narożnik 14 pt, nie pełna kapsuła).
  static func fieldShape() -> RoundedRectangle {
    RoundedRectangle(cornerRadius: fieldCorner, style: .continuous)
  }
}

/// Jedno pole „mów albo pisz” (stan 1a, szlif Z3): JEDEN `TextField` o stałej tożsamości dla nagrania i pisania. Fala,
/// PL/EN i stop (nagranie) albo znak ↵ (pisanie) są warunkowe WOKÓŁ tego samego pola, więc przy
/// `typedWhileRecording` fokus i kursor przeżywają przejście i pierwszy wpisany znak nie ginie. Enter na pustym polu
/// w nagraniu kończy je i wysyła, Esc zamyka.
struct GlaukaInputCapsule: View {
  let conversation: GlaukaConversation
  var levels: [Double] = []
  var heard: String?
  let actions: GlaukaPetActions
  var picker: GlaukaPerspectivePicker?
  /// Runda 3: wiersz pytania w powierzchni rozmowy — bez własnego tła, obrysu i znaku ↵ (linia klawiszy go niesie).
  var embedded = false
  /// Odnośniki pod odpowiedzią: `↑ ↓ ↵ esc` z pola idą najpierw tu (true = obsłużone, pole klawisza nie dostaje).
  var linkKey: ((GlaukaLinks.Key, Bool) -> Bool)?
  @FocusState private var focused: Bool

  private var listening: Bool { conversation.phase == .recording }
  /// Stały kształt przygaszonej fali w pisaniu (makieta 02 „Piszesz”).
  static let restWave: [Double] = [0.2, 0.35, 0.55, 0.8, 0.5, 0.3, 0.6, 0.9, 0.55, 0.35, 0.7, 0.45, 0.25, 0.5, 0.75, 0.4, 0.3, 0.2]

  /// Podpowiedź pola w nagraniu: „I can't hear you…”, słowa na żywo albo „Listening… or type” (logika: MOCore).
  static func hint(_ c: GlaukaConversation, heard: String?) -> String {
    GlaukaInputHint.make(hearWarning: c.hearWarning, heard: heard).text
  }

  /// Szlif Z11c: słowa na żywo zwykłym tekstem (`tx`), „Listening…” przygaszone, ostrzeżenie pomarańczowe.
  private var prompt: Text {
    guard listening else { return Text(hintText).foregroundColor(WidgetUI.dim) }
    let h = GlaukaInputHint.make(hearWarning: conversation.hearWarning, heard: heard)
    let col: Color = switch h.tone {
    case .live: WidgetUI.tx
    case .warning: WidgetUI.cu
    case .idle: WidgetUI.dim
    }
    return Text(h.text).foregroundColor(col)
  }

  /// Słowa na żywo do nałożenia na puste pole (nil: nic nie słychać, ostrzeżenie albo coś wpisano).
  private var liveWords: String? {
    guard listening, conversation.draft.isEmpty else { return nil }
    let h = GlaukaInputHint.make(hearWarning: conversation.hearWarning, heard: heard)
    return h.tone == .live ? h.text : nil
  }

  /// Podpowiedź mówi, kto odpowie: „Ask Glauka” albo „Ask <doradca>” (pytanie z pola i z głosu idzie wtedy do niego).
  private var hintText: String { picker?.fieldHint(base: conversation.prompt) ?? conversation.prompt }

  /// 304 pt z Glauką, 360 pt z doradcą (nazwa w pigułce i podpowiedź bez obcięcia).
  private var width: CGFloat { picker?.fieldWidth ?? GlaukaCapsuleStyle.fieldWidth }

  var body: some View {
    HStack(spacing: 6) {
      // Fala tylko w nagraniu; w pisaniu sama podpowiedź i znak Return po prawej.
      if listening {
        GlaukaLevelsView(levels: levels, live: true, bars: GlaukaCapsuleStyle.waveBars)
          .frame(width: GlaukaCapsuleStyle.waveWidth, height: 16)
      }
      // Słowa na żywo nie idą przez `prompt:` (system przygasza podpowiedź do ok. 58 %) —
      // rysujemy je jasnym `Text` nałożonym na puste pole; „Listening… or type” zostaje podpowiedzią.
      TextField("", text: Binding(get: { conversation.draft }, set: { actions.setDraft($0) }),
                prompt: liveWords == nil ? prompt : Text(""), axis: .vertical)
        .textFieldStyle(.plain)
        .font(embedded ? WidgetUI.mono(12) : WidgetUI.sans(13.5))
        .overlay(alignment: .leading) {
          if let w = liveWords {
            Text(verbatim: w).font(embedded ? WidgetUI.mono(12) : WidgetUI.sans(13.5)).foregroundStyle(WidgetUI.tx)
              .lineLimit(1).truncationMode(.head).allowsHitTesting(false)
          }
        }
        .foregroundStyle(WidgetUI.tx)
        .lineLimit(listening ? 1...1 : 1...4)
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], phases: [.down, .repeat]) { k in
          guard let linkKey else { return .ignored }
          let key: GlaukaLinks.Key = k.key == .upArrow ? .up : k.key == .downArrow ? .down : k.key == .return ? .enter : .escape
          // `⇧↵` i inne kombinacje zostają w polu (nowa linia).
          if key == .enter, !k.modifiers.isEmpty { return .ignored }
          return linkKey(key, k.phase == .repeat) ? .handled : .ignored
        }
        .onSubmit { actions.submit() }
        .onExitCommand { actions.close() }
        .frame(maxWidth: .infinity, alignment: .leading)
      if listening {
        // Szlif Z11a/b: bez przycisku stop (kończy drugi klik w sowę albo Enter); język jako dwa segmenty „PL EN”.
        GlaukaLangSwitch(inputLang: conversation.inputLang, toggle: actions.toggleLang).padding(.trailing, 6)
      } else if !embedded {
        Text("↵").font(WidgetUI.sans(13.5)).foregroundStyle(WidgetUI.tx2)
          .frame(width: 28, height: GlaukaCapsuleStyle.fieldHeight).help("Return sends")
      }
    }
    .padding(.leading, embedded ? 0 : 12)
    .frame(width: embedded ? nil : width)
    .frame(maxWidth: embedded ? .infinity : nil, alignment: .leading)
    .frame(minHeight: embedded ? 16 : GlaukaCapsuleStyle.fieldHeight)
    .background(embedded ? nil : GlaukaCapsuleStyle.fieldShape().fill(GlaukaCapsuleStyle.fill))
    .overlay(embedded ? nil : GlaukaCapsuleStyle.fieldShape().strokeBorder(GlaukaCapsuleStyle.stroke, lineWidth: 1))
    .onAppear { DispatchQueue.main.async { focused = true } }
  }
}

/// Przełącznik języka w polu (makieta 02, szlif Z11b): dwa segmenty „PL EN” w jednej ramce 44 × 20 pt; aktywny w `tx`
/// na tle bieli 10 %, nieaktywny w `dim`. Klik przełącza.
struct GlaukaLangSwitch: View {
  let inputLang: String
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 0) {
        ForEach(Array(GlaukaInputHint.langSegments(inputLang).enumerated()), id: \.offset) { _, seg in
          Text(verbatim: seg.label).font(WidgetUI.mono(12, .semibold))
            .foregroundStyle(seg.on ? WidgetUI.tx : WidgetUI.dim)
            .frame(width: 21, height: 18)
            .background(seg.on ? RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.10)) : nil)
        }
      }
      .padding(1)
      .frame(width: 44, height: 20)
      .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(GlaukaCapsuleStyle.stroke, lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Language of what you say: PL or EN")
    .accessibilityLabel("Language: \(inputLang == "pl" ? "Polish" : "English")")
  }
}

/// Dymek rozmowy pod sową (WP-GLAUKA-ROZMOWA §9, runda 3): 348 pt szerokości, ≤ 360 pt wysokości (dłuższa treść przewija się
/// w środku). Nagłówek 12 pt: „‹ 2/3” · pytanie w 1 linii · głośnik · „New chat” · „×”; stan w trakcie („Listening: …”,
/// „Transcribing…”, „Thinking…”, „Go on…”); `say` 13 pt całe, pod nim `points` 12 pt; nad „Send to …” treść polecenia;
/// akcje jako pigułki w obrysie (1–3), w ich miejscu odliczanie zgody i linia wyniku.
struct GlaukaReplyBubble: View {
  let conversation: GlaukaConversation
  let actions: GlaukaPetActions
  var speaking = false
  var heard: String?
  var levels: [Double] = []
  var now: Double = 0
  /// Runda 3: rozmowa w powierzchni po lewej — bez nagłówka (niesie go wiersz adresata), tła, obrysu, cienia i ramek.
  var embedded = false
  /// Odnośnik pod odpowiedzią z fokusem klawiatury (`↑` z pola pytania); nil = żaden.
  var linkFocus: Int?
  /// Szkic bieżącej karty pod wcięciem (`GlaukaDraftCard.notchDraftId`): dopisek „under the notch” tylko przy nim.
  var notchDraftId: String?

  static let maxHeight: CGFloat = 360
  static let embeddedBodyCap: CGFloat = 200
  /// Środek (odpowiedź, punkty, polecenie) — reszta dymku mieści się w pozostałych ~130 pt.
  static let bodyCap: CGFloat = 226
  @State private var bodyHeight: CGFloat = 0

  /// Dymek ma treść do pokazania (pytanie, odpowiedź, stan, notka).
  static func hasContent(_ c: GlaukaConversation) -> Bool {
    c.you != nil || c.reply != nil || c.note != nil || c.voiceNote != nil || c.phase == .thinking
      || c.phase == .follow || !c.proposals.isEmpty || !c.exchanges.isEmpty
  }

  private var c: GlaukaConversation { conversation }

  var body: some View {
    if embedded { content } else { bubble }
  }

  private var cap: CGFloat { embedded ? GlaukaReplyBubble.embeddedBodyCap : GlaukaReplyBubble.bodyCap }
  private var size: CGFloat { embedded ? 12 : GlaukaReplyStyle.bodySize }

  /// Rozmowa bez ramek: Twoje słowa ze znakiem `›`, odpowiedź od kolumny 14 pt.
  private var content: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let q = question {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(verbatim: "›").font(WidgetUI.termMono()).foregroundStyle(WidgetUI.dim)
            .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
          Text(verbatim: q).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(3)
            .lineSpacing(SurfaceUI.bodyLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      inner
    }
  }

  private var bubble: some View {
    inner
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(width: GlaukaPetLayout.bubbleWidth, alignment: .leading)
    // Galeria 1A (projekt §1.2): dymek na pełnym `stage`, obrys bieli 16 %, cień — nie zlewa się z oknem pod spodem.
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(WidgetUI.stage))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
      .strokeBorder(Color.white.opacity(GlaukaReplyStyle.strokeAlpha), lineWidth: 1))
    .shadow(color: Color.black.opacity(GlaukaReplyStyle.shadowAlpha), radius: GlaukaReplyStyle.shadowRadius / 2,
            y: GlaukaReplyStyle.shadowY)
  }

  private var inner: some View {
    VStack(alignment: .leading, spacing: embedded ? 6 : 8) {
      if !embedded { header }
      if let st = status {
        HStack(spacing: 6) {
          if c.phase == .recording || c.phase == .follow {
            GlaukaLevelsView(levels: levels, live: c.phase == .recording).frame(width: 44, height: 12)
          }
          Text(verbatim: st).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
            .lineLimit(1).truncationMode(.head)
        }
        .padding(.leading, embedded ? GlaukaSurfaceStyle.column : 0)
      }
      if hasBody, embedded {
        // Na powierzchni przewija się cała treść (`SurfaceScroll`), bez drugiego przewijania w środku.
        bodyContent.padding(.leading, GlaukaSurfaceStyle.column)
      } else if hasBody {
        ScrollView(.vertical, showsIndicators: bodyHeight > cap) {
          bodyContent
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { g in Color.clear.preference(key: GlaukaBubbleBodyKey.self, value: g.size.height) })
        }
        .frame(height: min(max(bodyHeight, 1), cap))
        .padding(.leading, embedded ? GlaukaSurfaceStyle.column : 0)
        .onPreferenceChange(GlaukaBubbleBodyKey.self) { bodyHeight = $0 }
      }
      actionsRow
      if let n = c.note {
        Text(verbatim: n).font(embedded ? SurfaceUI.body() : WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
      if let v = c.voiceNote {
        Text(verbatim: v).font(embedded ? SurfaceUI.body() : WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: nagłówek

  private var question: String? { c.you }

  private var header: some View {
    HStack(spacing: 6) {
      if let p = c.position {
        Button(action: actions.previous) {
          Text(verbatim: "‹ \(p.index)/\(p.count)").font(WidgetUI.mono(12)).foregroundStyle(p.index > 1 ? WidgetUI.tx2 : WidgetUI.dim)
        }
        .buttonStyle(.plain).disabled(p.index <= 1).help("Previous")
        if c.browsing {
          Button(action: actions.next) { Text(verbatim: "›").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2) }
            .buttonStyle(.plain).help("Next")
        }
      }
      Text(verbatim: question ?? c.prompt)
        .font(WidgetUI.sans(12.5)).foregroundStyle(WidgetUI.dim)
        .lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: actions.toggleMute) {
        GlaukaSpeakerGlyph(muted: c.muted, active: speaking).frame(width: 16, height: 14)
          .frame(width: 22, height: 18).contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(c.muted ? "Unmute" : "Mute").accessibilityLabel(c.muted ? "Unmute" : "Mute")
      Button(action: actions.newChat) {
        Text("New chat").font(WidgetUI.sans(12.5, .semibold)).foregroundStyle(WidgetUI.tx)
      }
      .buttonStyle(.plain).help("Start a new conversation")
      Button(action: actions.close) {
        Text(verbatim: "×").font(WidgetUI.sans(15)).foregroundStyle(WidgetUI.tx2).frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
    }
  }

  private var status: String? {
    // W powierzchni nagranie widać w wierszu pytania (fala i słowa) — bez drugiej linii „Listening”.
    if embedded, c.phase == .recording || c.phase == .follow { return nil }
    switch c.phase {
    case .recording:
      let h = (heard ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return h.isEmpty ? "Listening…" : "Listening: …" + String(h.suffix(40))
    case .transcribing: return "Transcribing…"
    case .thinking: return c.thinkingLine(now: now)
    case .follow: return "Go on…"
    default: return nil
    }
  }

  // MARK: treść

  private var hasBody: Bool {
    c.reply != nil || c.modelNote != nil || !c.points.isEmpty || !c.outgoingShown.isEmpty || !c.proposals.isEmpty || draftFor != nil || held != nil
      || !c.links.isEmpty || c.source != nil || !c.reads.isEmpty
  }

  /// Adresat szkicu z pokazanej odpowiedzi (karta pod wcięciem).
  private var draftFor: String? { c.phase == .thinking ? nil : c.shown?.draftFor }
  private var draftUnderNotch: Bool { c.shownIndex.map { c.underNotch(at: $0, cardDraftId: notchDraftId) } ?? false }
  /// Prompt, który czeka za innym szkicem (tekst do skopiowania).
  private var held: GlaukaHeldPrompt? { c.phase == .thinking ? nil : c.shown?.held }

  private var bodyContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      // Potwierdzenie zmiany modelu (złożone przez usługę): znak ✓ w kolumnie znaku, kolor zwykłej wartości.
      if let n = c.modelNote {
        // Znak w kolumnie znaku powierzchni (pod „›”), tekst w kolumnie odpowiedzi.
        if embedded { SurfaceSignRow(sign: "✓", text: n, tone: SurfaceUI.confirmation, signTone: SurfaceUI.confirmation).padding(.leading, -GlaukaSurfaceStyle.column) }
        else { Text(verbatim: "✓ " + n).font(WidgetUI.sans(size)).foregroundStyle(WidgetUI.tx2).fixedSize(horizontal: false, vertical: true) }
      }
      if let r = c.reply {
        Text(verbatim: r)
          .font(embedded ? SurfaceUI.body() : WidgetUI.sans(size)).foregroundStyle(WidgetUI.tx)
          .lineSpacing(embedded ? SurfaceUI.bodyLineSpacing : GlaukaReplyStyle.bodyLine - GlaukaReplyStyle.bodySize)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !c.points.isEmpty {
        VStack(alignment: .leading, spacing: 3) {
          ForEach(Array(c.points.enumerated()), id: \.offset) { _, pt in
            Text(verbatim: (embedded ? "· " : "") + pt).font(embedded ? SurfaceUI.body() : WidgetUI.sans(GlaukaReplyStyle.pointSize)).foregroundStyle(WidgetUI.tx2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      // Znak `→` w kolumnie znaku (treść stoi od kolumny 14 pt).
      if let d = draftFor {
        GlaukaDraftForRow(name: d, underNotch: draftUnderNotch).padding(.leading, embedded ? -GlaukaSurfaceStyle.column : 0)
      }
      if let h = held {
        GlaukaHeldPromptRows(held: h, copy: c.browsing ? nil : actions.copyText)
          .padding(.leading, embedded ? -GlaukaSurfaceStyle.column : 0)
      }
      // Odnośniki do wpisów historii, zdanie o źródle i pliki z wiadomości: znak w kolumnie znaku powierzchni.
      if !c.links.isEmpty || c.source != nil || !c.reads.isEmpty {
        GlaukaAnswerSources(links: c.links, source: c.source, reads: c.reads, focus: linkFocus, now: now, open: actions.openLink)
          .padding(.leading, embedded ? -GlaukaSurfaceStyle.column : 0)
      }
      ForEach(c.outgoingShown) { o in
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: "To \(o.name)").font(embedded ? SurfaceUI.body(.semibold) : WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.dim)
          // cała treść polecenia: właściciel zatwierdza dokładnie to, co widzi (dymek przewija się w środku)
          Text(verbatim: o.text).font(embedded ? SurfaceUI.body() : WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
            .fixedSize(horizontal: false, vertical: true).help(o.text)
        }
        .padding(.horizontal, embedded ? 0 : 8).padding(.vertical, embedded ? 0 : 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(embedded ? nil : RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
      }
      ForEach(c.proposals) { p in
        GlaukaProposalBlock(proposal: p, compact: c.proposals.count > 1 || p.shown.count > 2,
                            busy: c.busyProposal, flat: embedded, tap: { actions.tapProposal(p.id) })
      }
    }
  }

  // MARK: akcje

  @ViewBuilder private var actionsRow: some View {
    if let cd = c.countdown {
      HStack(spacing: 10) {
        Text(verbatim: "\(cd.text)… \(cd.secondsLeft(now: now))")
          .font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx)
          .lineLimit(1)
        Button(action: actions.cancelCountdown) { Text("Cancel").lineLimit(1) }
          .moButton(.secondary, size: .small)
      }
    } else if !c.suggestions.isEmpty {
      GlaukaPillFlow(spacing: 6) {
        ForEach(c.suggestions) { s in
          // odpowiedź agentowi (confirm) odróżniona kolorem tekstu jak na module; obrys bez zmian
          // Adresat musi być widać: za długa nazwa traci środek, pełna etykieta jest w podpowiedzi.
          Button(action: { actions.tapSuggestion(s.id) }) {
            Text(verbatim: s.fullLabel).lineLimit(1).truncationMode(.middle).foregroundStyle(s.run == .confirm ? WidgetUI.cu : WidgetUI.tx)
          }
            .moButton(.secondary, size: .small)
            .disabled(c.busyProposal != nil)
            .opacity(c.busyProposal == nil || c.busyProposal == s.id ? 1 : 0.4)
            .help(s.kind == .send ? "Sends the prompt above" : s.fullLabel)
            .accessibilityLabel(s.fullLabel)
        }
      }
    }
  }
}

/// `→ Draft for Invoices · under the notch`: prompt z tej odpowiedzi czeka na karcie szkicu (tam jest Send). Dopisek
/// tylko przy wymianie, której szkic jest bieżącą kartą; po wysłaniu, zamknięciu albo nowszej wymianie — samo „Draft for X”.
struct GlaukaDraftForRow: View {
  let name: String
  var underNotch = true

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "→").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
      (Text(verbatim: "Draft for ").foregroundColor(SurfaceUI.value)
        + Text(verbatim: name).fontWeight(.semibold).foregroundColor(SurfaceUI.text)
        + Text(verbatim: underNotch ? " · under the notch" : "").foregroundColor(SurfaceUI.value))
        .font(SurfaceUI.body()).lineLimit(2).truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
    }
    .help(underNotch ? "Draft for \(name) · under the notch" : "Draft for \(name)")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(underNotch ? "Draft for \(name) is under the notch" : "Draft for \(name)")
  }
}

/// Prompt, który nie stanął na karcie, bo pod wcięciem czeka inny szkic: wiersz `→ Draft for b waits until…`, pod nim
/// cały prompt zwykłym tekstem (zaznaczalny) i „Copy” (sam schowek). Wysyłki tu nie ma.
struct GlaukaHeldPromptRows: View {
  let held: GlaukaHeldPrompt
  /// nil = bez przycisku (starsza wymiana).
  var copy: ((String) -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: "→").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
          .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
        Text(verbatim: held.waitLine).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
        Text(verbatim: held.prompt).font(SurfaceUI.body()).foregroundStyle(WidgetUI.tx2)
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        if let copy {
          Button(action: { copy(held.prompt) }) { Text("Copy").lineLimit(1) }
            .moButton(.secondary, size: .small)
            .help("Copies the prompt for \(held.name). Nothing is sent.")
            .accessibilityLabel("Copy the prompt for \(held.name)")
        }
      }
      .padding(.leading, GlaukaSurfaceStyle.column)
    }
  }
}

/// Wcześniejsza wymiana rozmowy (bez akcji): Twoje słowa ze znakiem `›`, odpowiedź i punkty od kolumny znaku.
struct GlaukaExchangeRows: View {
  let exchange: GlaukaExchange
  var now: Double = 0
  /// Odnośnik z wcześniejszej odpowiedzi też otwiera wpis.
  var open: (GlaukaLink) -> Void = { _ in }
  /// Szkic tej wymiany jest bieżącą kartą (`GlaukaConversation.underNotch`).
  var underNotch = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if !exchange.you.isEmpty {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(verbatim: "›").font(WidgetUI.termMono()).foregroundStyle(WidgetUI.dim)
            .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
          Text(verbatim: exchange.you).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(3)
            .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        if let n = exchange.modelNote {
          SurfaceSignRow(sign: "✓", text: n, tone: SurfaceUI.confirmation, signTone: SurfaceUI.confirmation).padding(.leading, -GlaukaSurfaceStyle.column)
        }
        if let r = exchange.say {
          Text(verbatim: r).font(SurfaceUI.body()).foregroundStyle(WidgetUI.tx)
            .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
        }
        if !exchange.points.isEmpty {
          VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(exchange.points.enumerated()), id: \.offset) { _, pt in
              Text(verbatim: "· " + pt).font(SurfaceUI.body()).foregroundStyle(WidgetUI.tx2)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        if let d = exchange.draftFor {
          GlaukaDraftForRow(name: d, underNotch: underNotch).padding(.leading, -GlaukaSurfaceStyle.column)
        }
        if let h = exchange.held { GlaukaHeldPromptRows(held: h).padding(.leading, -GlaukaSurfaceStyle.column) }
        // Wcześniejsza odpowiedź: odnośniki i źródło zostają; prośba o odczyt obowiązuje tylko w najnowszej.
        if !exchange.links.isEmpty || exchange.source != nil {
          GlaukaAnswerSources(links: exchange.links, source: exchange.source, reads: exchange.reads.filter { $0.state == .refused }, now: now, open: open)
            .padding(.leading, -GlaukaSurfaceStyle.column)
        }
      }
      .padding(.leading, GlaukaSurfaceStyle.column)
    }
  }
}

private struct GlaukaBubbleBodyKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Pigułki akcji w wierszach (zawijane, gdy trzy etykiety nie mieszczą się w jednym wierszu).
struct GlaukaPillFlow: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 272
    var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
    for v in subviews {
      let s = v.sizeThatFits(.unspecified)
      if x > 0 && x + s.width > width { x = 0; y += row + spacing; row = 0 }
      x += s.width + spacing
      maxX = max(maxX, x - spacing)
      row = max(row, s.height)
    }
    return CGSize(width: min(width, maxX), height: y + row)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
    for v in subviews {
      let s = v.sizeThatFits(.unspecified)
      if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
      v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
      x += s.width + spacing
      row = max(row, s.height)
    }
  }
}

/// Głośnik (mówi / cisza), rysowany ścieżką.
struct GlaukaSpeakerGlyph: View {
  let muted: Bool
  var active = false

  var body: some View {
    Canvas { g, size in
      let h = size.height, w = size.width
      var body = Path()
      body.move(to: CGPoint(x: 0, y: h * 0.35))
      body.addLine(to: CGPoint(x: w * 0.25, y: h * 0.35))
      body.addLine(to: CGPoint(x: w * 0.5, y: h * 0.1))
      body.addLine(to: CGPoint(x: w * 0.5, y: h * 0.9))
      body.addLine(to: CGPoint(x: w * 0.25, y: h * 0.65))
      body.addLine(to: CGPoint(x: 0, y: h * 0.65))
      body.closeSubpath()
      let col = active && !muted ? WidgetUI.tx : WidgetUI.tx2
      g.fill(body, with: .color(col))
      var waves = Path()
      if muted {
        waves.move(to: CGPoint(x: w * 0.65, y: h * 0.3)); waves.addLine(to: CGPoint(x: w * 0.98, y: h * 0.7))
        waves.move(to: CGPoint(x: w * 0.98, y: h * 0.3)); waves.addLine(to: CGPoint(x: w * 0.65, y: h * 0.7))
      } else {
        waves.addArc(center: CGPoint(x: w * 0.5, y: h * 0.5), radius: w * 0.25, startAngle: .degrees(-40), endAngle: .degrees(40), clockwise: false)
        waves.move(to: CGPoint(x: w * 0.5 + w * 0.45 * cos(-0.8), y: h * 0.5 + w * 0.45 * sin(-0.8)))
        waves.addArc(center: CGPoint(x: w * 0.5, y: h * 0.5), radius: w * 0.45, startAngle: .degrees(-46), endAngle: .degrees(46), clockwise: false)
      }
      g.stroke(waves, with: .color(col), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }
    .accessibilityHidden(true)
  }
}

/// Propozycja z rozmowy: najpierw dokładnie to, co zrobi klik (komu i jaki prompt; jaki cel auto), pod spodem jedna
/// pigułka. Plan = jedna wysyłka do wszystkich swoich odbiorców, więc pigułka wymienia ich wszystkich.
struct GlaukaProposalBlock: View {
  let proposal: GlaukaProposal
  /// Kilka wiadomości albo propozycji: prompt w 2 liniach (pełny w podpowiedzi), inaczej do 4.
  var compact = false
  let busy: String?
  /// Runda 3: w powierzchni rozmowy bez tła wiadomości (zakaz ramki w ramce).
  var flat = false
  let tap: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(proposal.shown.enumerated()), id: \.offset) { _, item in
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: item.label).font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.dim)
          Text(verbatim: item.text)
            .font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2)
            .lineLimit(compact ? 2 : 4).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .help(item.text)
        }
        .padding(.horizontal, flat ? 0 : 10)
        .padding(.vertical, flat ? 0 : 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(flat ? nil : RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.05)))
        .accessibilityElement(children: .combine)
      }
      Button(action: tap) { Text(verbatim: proposal.label).lineLimit(1) }
        .moButton(.primary, size: .small)
        .disabled(busy != nil)
        .opacity(busy == nil || busy == proposal.id ? 1 : 0.4)
    }
  }
}

/// Przycisk w kapsule: ołówek, fala albo kwadrat stopu (rysowane ścieżką, bez zasobów).
struct CapsuleIconButton: View {
  enum Kind { case pencil, wave, stop }
  let kind: Kind
  var active = false
  let help: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        switch kind {
        case .pencil:
          PencilGlyph().stroke(WidgetUI.tx, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            .frame(width: 15, height: 15)
        case .wave:
          WaveGlyph().stroke(WidgetUI.tx, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .frame(width: 15, height: 13)
        case .stop:
          Circle().strokeBorder(WidgetUI.cu, lineWidth: 1.5).frame(width: 24, height: 24)
          RoundedRectangle(cornerRadius: 2).fill(WidgetUI.cu).frame(width: 8, height: 8)
        }
      }
      .frame(width: GlaukaCapsuleStyle.button, height: GlaukaCapsuleStyle.height)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
  }
}

/// Ołówek w kwadracie (wzór ChatGPT: „edit”).
struct PencilGlyph: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    let w = r.width, h = r.height
    // Ramka otwarta w prawym górnym rogu.
    p.move(to: CGPoint(x: r.minX + w * 0.48, y: r.minY + h * 0.12))
    p.addLine(to: CGPoint(x: r.minX + w * 0.2, y: r.minY + h * 0.12))
    p.addQuadCurve(to: CGPoint(x: r.minX + w * 0.08, y: r.minY + h * 0.24), control: CGPoint(x: r.minX + w * 0.08, y: r.minY + h * 0.12))
    p.addLine(to: CGPoint(x: r.minX + w * 0.08, y: r.minY + h * 0.8))
    p.addQuadCurve(to: CGPoint(x: r.minX + w * 0.2, y: r.minY + h * 0.92), control: CGPoint(x: r.minX + w * 0.08, y: r.minY + h * 0.92))
    p.addLine(to: CGPoint(x: r.minX + w * 0.76, y: r.minY + h * 0.92))
    p.addQuadCurve(to: CGPoint(x: r.minX + w * 0.88, y: r.minY + h * 0.8), control: CGPoint(x: r.minX + w * 0.88, y: r.minY + h * 0.92))
    p.addLine(to: CGPoint(x: r.minX + w * 0.88, y: r.minY + h * 0.52))
    // Ołówek po skosie.
    p.move(to: CGPoint(x: r.minX + w * 0.4, y: r.minY + h * 0.6))
    p.addLine(to: CGPoint(x: r.minX + w * 0.42, y: r.minY + h * 0.46))
    p.addLine(to: CGPoint(x: r.minX + w * 0.8, y: r.minY + h * 0.08))
    p.addQuadCurve(to: CGPoint(x: r.minX + w * 0.94, y: r.minY + h * 0.22), control: CGPoint(x: r.minX + w * 0.96, y: r.minY + h * 0.06))
    p.addLine(to: CGPoint(x: r.minX + w * 0.56, y: r.minY + h * 0.58))
    p.closeSubpath()
    return p
  }
}

/// Fala głosu: pięć pionowych kresek różnej wysokości (wzór ChatGPT).
struct WaveGlyph: Shape {
  func path(in r: CGRect) -> Path {
    var p = Path()
    let hs: [CGFloat] = [0.36, 0.72, 1.0, 0.72, 0.36]
    for (i, h) in hs.enumerated() {
      let x = r.minX + r.width * (CGFloat(i) + 0.5) / CGFloat(hs.count)
      p.move(to: CGPoint(x: x, y: r.midY - r.height * h / 2))
      p.addLine(to: CGPoint(x: x, y: r.midY + r.height * h / 2))
    }
    return p
  }
}

/// Poziom głosu w trakcie nagrania (ostatnie próbki jako kreski).
struct GlaukaLevelsView: View {
  let levels: [Double]
  var live = true
  /// nil = dawny układ (18 kresek na całą szerokość); liczba = kreski 2 pt z odstępem 2 pt (runda 3, poprawka 7).
  var bars: Int? = nil

  var body: some View {
    Canvas { g, size in
      let color = live ? WidgetUI.cu : WidgetUI.dim
      if let n = bars {
        let tail = Array(levels.suffix(n))
        let pad = Array(repeating: 0.0, count: max(0, n - tail.count)) + tail
        for (i, v) in pad.enumerated() {
          let h = max(3, size.height * CGFloat(min(1, max(0, v))))
          let r = CGRect(x: CGFloat(i) * 4, y: (size.height - h) / 2, width: 2, height: h)
          g.fill(Path(roundedRect: r, cornerRadius: 1), with: .color(color))
        }
        return
      }
      let n = 18
      let tail = Array(levels.suffix(n))
      let pad = Array(repeating: 0.0, count: max(0, n - tail.count)) + tail
      let step = size.width / CGFloat(n)
      for (i, v) in pad.enumerated() {
        let h = max(3, size.height * CGFloat(min(1, max(0, v))))
        let r = CGRect(x: CGFloat(i) * step + step * 0.3, y: (size.height - h) / 2, width: step * 0.4, height: h)
        g.fill(Path(roundedRect: r, cornerRadius: step * 0.2), with: .color(color))
      }
    }
    .accessibilityHidden(true)
  }
}
