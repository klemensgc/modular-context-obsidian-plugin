// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §2 stany 1b–9, §10; makiety 03·1–03·6): to, co wisi pod wcięciem
// w pętli ⌥V — linia „patrzy i słucha” (miniatura z ×, fala, słowa, PL/EN), pytanie o sekret na zrzucie, karta szkicu
// (lista agentów pod wcięciem w szerokości rozłożonego widgetu + rozszerzenie 340 pt obok niej —
// zdanie Glauki, prompt mono tylko do czytania, „Tell Glauka what to change” [mikrofon], „Copy · Close”;
// rozszerzenie stoi 12 pt od skorupy na wysokości adresata, bez linii łączącej; geometria `GlaukaExtensionLayout`), wiersz
// „Sent” i linia
// odłożonego szkicu („Glauka · Draft for X · 2m · Open” z bursztynową kropką). Stan trzyma sterownik Glauki
// (`GlaukaPetController`, automaty `GlaukaDraftCard` i `GlaukaLookSession` z MOCore) i oddaje go przez
// `WidgetR3Bridge.glaukaCard`; rysuje W1 (`WidgetController`) w panelu `GlaukaCardPanel` przyklejonym pod skorupą.
// Teksty po angielsku; kolory z `WidgetUI`, błękit tylko na obwódce adresata.
import AppKit
import Combine
import MOCore
import SwiftUI

enum GlaukaCardLayout {
  /// Szerokość jednowierszowych stanów pod wcięciem (linia „patrzy”, sekret, Sent, odłożony szkic) — bez zmian.
  static let width: CGFloat = 520
  static let maxHeight: CGFloat = 300
  static let rowHeight: CGFloat = 22
  /// Obrys pigułek karty (makieta 03 --track).
  static let track = Color(.sRGB, red: 0x3A / 255, green: 0x35 / 255, blue: 0x30 / 255, opacity: 1)
  /// Pigułka Send pod powodem wyboru (makieta 03): 26 pt przycisku + 6 pt odstępów.
  static let sendPill: CGFloat = 32
  static let rowsTop: CGFloat = 38
  /// Środek kropki wiersza od lewej krawędzi prawej strony.
  static let dotInset: CGFloat = 12
  static let dot: CGFloat = 8
  static let pad: CGFloat = 16
  static let lineHeight: CGFloat = 40
  static let maxVisibleRows = 7  // 7 × 26 pt + powód + pigułka Send mieści kartę w 300 pt
}

/// Stan rysowany przez W1 (pisze wyłącznie sterownik Glauki).
final class GlaukaCardStore: ObservableObject {
  @Published var card = GlaukaDraftCard()
  @Published var look = GlaukaLookSession()
  @Published var now: Double = 0
  @Published var edit = ""
  /// Mikrofon pola poprawki nagrywa.
  @Published var editListening = false
  @Published var thumb: CGImage?
  @Published var heard = ""
  @Published var levels: [Double] = []
  @Published var lang = "EN"
  /// Zdanie bez karty (brak zgody, menedżer haseł, błąd) — 4 s; `settings` = przycisk „Open Settings”.
  @Published var sentence: String?
  @Published var settingsButton = false
  /// Bez widgetu przy wcięciu: dymek z promptem i Copy (projekt §2 „Karta wymaga widgetu”).
  @Published var bubbleOnly = false
  /// Runda 4: karta stoi pod garbem Glauki (przerwa `below` pod pasem) — zaokrąglona góra skorupy.
  @Published var underHump = false
  /// Projekt 2026-11-18: szerokość listy i strona rozszerzenia (liczy W1 z ekranu przed położeniem panelu).
  @Published var ext = GlaukaExtensionLayout()
  /// Ruch (punkt wysyłki, przesuw kresek, gaśnięcie podświetlenia) z zegara klatek `TimelineView(.animation)`;
  /// uprząż kadrów wyłącza go i podaje `now` sama.
  var liveClock = true

  var visible: Bool {
    look.active || card.isOpen || card.phase == .parked || sentence != nil
  }

  /// Na ekranie stoi karta szkicu (lista + rozszerzenie), nie linia jednowierszowa.
  var isCardScene: Bool {
    guard !look.active, !bubbleOnly, card.isOpen else { return false }
    switch card.phase {
    case .thinking, .sent: return false
    default: return true
    }
  }
}

struct GlaukaCardActions {
  var pick: (String) -> Void = { _ in }
  var send: () -> Void = {}
  var copy: () -> Void = {}
  var escape: () -> Void = {}
  var revise: (String) -> Void = { _ in }
  var undo: () -> Void = {}
  var micEdit: () -> Void = {}
  var openTerminal: () -> Void = {}
  var reopen: () -> Void = {}
  var discard: () -> Void = {}
  var dropShot: () -> Void = {}
  var submitLook: () -> Void = {}
  var secret: (GlaukaSecretChoice) -> Void = { _ in }
  var openSettings: () -> Void = {}
  var toggleLang: () -> Void = {}
  var setEdit: (String) -> Void = { _ in }
  /// Klik w „click to arm” na cichej karcie z rozmowy (także przez VoiceOver).
  var wake: () -> Void = {}
}

struct GlaukaCardRoot: View {
  @ObservedObject var store: GlaukaCardStore
  var actions: GlaukaCardActions

  /// Który widok stoi (przejście 0,18 s między linią „patrzy”, „Looking…”, kartą i wierszem Sent).
  private var scene: String {
    if store.look.active { if case .askingSecret = store.look.phase { return "secret" }; return "look" }
    switch store.card.phase {
    case .thinking: return "thinking"
    case .sent: return "sent"
    default: break
    }
    if store.card.isOpen { return "card" }
    if store.card.phase == .parked { return "parked" }
    return store.sentence == nil ? "none" : "sentence"
  }

  /// Karta szkicu: lista + przerwa + rozszerzenie; pozostałe stany: 520 pt pod wcięciem.
  private var width: CGFloat {
    store.isCardScene ? store.ext.windowWidth : GlaukaCardLayout.width
  }

  var body: some View {
    content
      .id(scene)
      .transition(.opacity)
      .animation(.easeInOut(duration: WidgetGlaukaYield.moveSeconds), value: scene)
      .frame(width: width, alignment: .top)
      .frame(maxHeight: .infinity, alignment: .top)
      .environment(\.colorScheme, .dark)
      .environment(\.glaukaCardTopRadius, store.underHump ? 18 : 0)
  }

  @ViewBuilder private var content: some View {
    Group {
      if store.look.active {
        if case let .askingSecret(kinds) = store.look.phase {
          GlaukaSecretLine(kinds: kinds, actions: actions)
        } else {
          GlaukaLookLine(store: store, actions: actions)
        }
      } else if store.card.phase == .thinking {
        GlaukaThinkingLine(thumb: store.thumb, words: store.heard)
      } else if case let .sent(text) = store.card.phase {
        GlaukaSentLine(name: store.card.target?.name ?? "", prompt: store.card.draft?.prompt ?? "", text: text)
      } else if store.card.isOpen {
        if store.bubbleOnly {
          GlaukaDraftBubble(store: store, actions: actions)
        } else {
          GlaukaDraftCardView(store: store, actions: actions)
        }
      } else if let line = store.card.parkedLine(now: store.now) {
        GlaukaParkedLine(text: line, waiting: store.card.waitingLabel, actions: actions)
      } else if let s = store.sentence {
        GlaukaSentenceLine(text: s, settings: store.settingsButton, actions: actions)
      }
    }
  }
}

// MARK: - skorupa

private struct GlaukaCardTopRadiusKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
  var glaukaCardTopRadius: CGFloat {
    get { self[GlaukaCardTopRadiusKey.self] }
    set { self[GlaukaCardTopRadiusKey.self] = newValue }
  }
}

private struct CardShell<Content: View>: View {
  var content: Content
  /// Runda 4: karta pod garbem stoi w przerwie pod pasem — górne narożniki 18 pt; przyklejona do pasa — płaska góra.
  @Environment(\.glaukaCardTopRadius) private var top
  init(@ViewBuilder _ c: () -> Content) { content = c() }
  var body: some View {
    content
      .frame(width: GlaukaCardLayout.width, alignment: .topLeading)
      .background(UnevenRoundedRectangle(cornerRadii: .init(topLeading: top, bottomLeading: 18, bottomTrailing: 18, topTrailing: top))
        .fill(WidgetUI.shell))
  }
}

// MARK: - linia „patrzy i słucha” (03·1)

struct GlaukaThumb: View {
  var image: CGImage?
  var onDrop: (() -> Void)?
  var body: some View {
    ZStack(alignment: .topTrailing) {
      Group {
        if let image {
          Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
        } else {
          WidgetUI.card
        }
      }
      .frame(width: 44, height: 28)
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .overlay(RoundedRectangle(cornerRadius: 4).stroke(WidgetUI.hairline, lineWidth: 1))
      if let onDrop {
        Button(action: onDrop) {
          Text("×").font(WidgetUI.sans(12, .semibold)).foregroundStyle(WidgetUI.tx)
            .frame(width: 14, height: 14).background(Circle().fill(Color.black))
        }
        .buttonStyle(.plain).offset(x: 5, y: -5)
        .help("Drop the shot")
      }
    }
  }
}

struct GlaukaWave: View {
  var levels: [Double]
  var body: some View {
    // Runda 3 (poprawka 10): ta sama fala co w polu przy sowie — sześć kresek 2 pt, odstęp 2 pt, do 16 pt.
    HStack(spacing: 2) {
      ForEach(0..<GlaukaCapsuleStyle.waveBars, id: \.self) { i in
        let v = i < levels.count ? levels[levels.count - 1 - i] : 0.08
        Capsule().fill(WidgetUI.cu).frame(width: 2, height: max(3, CGFloat(min(1, v)) * 16))
      }
    }
    .frame(height: 16)
  }
}

struct GlaukaLookLine: View {
  @ObservedObject var store: GlaukaCardStore
  var actions: GlaukaCardActions
  var body: some View {
    CardShell {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 10) {
          GlaukaThumb(image: store.thumb, onDrop: store.look.shot == nil ? nil : actions.dropShot)
          if GlaukaLookHint.showsWave(store.look.phase) { GlaukaWave(levels: store.levels) }
          Text(GlaukaLookLineText.line(phase: store.look.phase, heard: store.heard,
                                       livePartials: store.look.livePartials, spoke: store.look.spoke))
            .font(WidgetUI.sans(13)).foregroundStyle(store.heard.isEmpty ? WidgetUI.tx2 : WidgetUI.tx)
            .lineLimit(1).truncationMode(.head)
          Spacer(minLength: 4)
          // Z16b: ten sam przełącznik „PL EN” co w polu przy sowie (Z11b).
          GlaukaLangSwitch(inputLang: store.lang.lowercased(), toggle: actions.toggleLang)
        }
        Text(GlaukaLookHint.line(lookKey: lookKey, phase: store.look.phase))
          .font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
      .padding(.horizontal, GlaukaCardLayout.pad).padding(.top, 8).padding(.bottom, 10)
    }
  }
  private var lookKey: String { WidgetSettingsStore.app.value.lookHotkey?.display ?? "⌥V" }
}

struct GlaukaSecretLine: View {
  var kinds: [String]
  var actions: GlaukaCardActions
  var body: some View {
    CardShell {
      VStack(alignment: .leading, spacing: 8) {
        Text(GlaukaLookPolicy.secretQuestion).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        Text(GlaukaLookPolicy.secretNote).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2)
        // Z17d: pigułki w obrysie jak Send; domyślna pomarańczowa i z ↵ (Enter wybiera ją w `loopKey`).
        HStack(spacing: 8) {
          pill("Send text only", primary: GlaukaLookPolicy.secretDefault == .textOnly) { actions.secret(.textOnly) }
          pill("Send anyway", primary: GlaukaLookPolicy.secretDefault == .anyway) { actions.secret(.anyway) }
          pill("Cancel") { actions.secret(.cancel) }
        }
      }
      .padding(.horizontal, GlaukaCardLayout.pad).padding(.vertical, 12)
    }
  }
  private func pill(_ t: String, primary: Bool = false, _ a: @escaping () -> Void) -> some View {
    Button(action: a) {
      HStack(spacing: 5) {
        Text(t).font(WidgetUI.sans(13, .semibold))
        if primary { Text("↵").font(WidgetUI.sans(12)).opacity(0.75) }
      }
      .foregroundStyle(primary ? WidgetUI.cu : WidgetUI.tx)
      .lineLimit(1).fixedSize().padding(.horizontal, 12).frame(height: 26)
      .overlay(RoundedRectangle(cornerRadius: 13, style: .circular)
        .strokeBorder(primary ? WidgetUI.cu.opacity(0.55) : WidgetUI.dim.opacity(0.4), lineWidth: 1))
      .contentShape(RoundedRectangle(cornerRadius: 13, style: .circular))
    }.buttonStyle(.plain)
  }
}

struct GlaukaThinkingLine: View {
  var thumb: CGImage?
  var words: String = ""
  var body: some View {
    CardShell {
      HStack(spacing: 10) {
        if thumb != nil { GlaukaThumb(image: thumb) }
        Text(GlaukaLookLineText.looking(words: words)).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
          .lineLimit(1).truncationMode(.tail)
        Spacer()
        Text("esc").font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
      .padding(.horizontal, GlaukaCardLayout.pad).frame(height: GlaukaCardLayout.lineHeight)
    }
  }
}

struct GlaukaSentLine: View {
  var name: String
  var prompt: String
  var text: String
  var body: some View {
    CardShell {
      HStack(spacing: 8) {
        Text(name).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        Text("←").foregroundStyle(SuperagentUI.blue)
        Text(prompt).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1)
        Spacer(minLength: 6)
        Text("Sent").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.green)
      }
      .padding(.horizontal, GlaukaCardLayout.pad).frame(height: GlaukaCardLayout.lineHeight)
      .help(text)
    }
  }
}

struct GlaukaParkedLine: View {
  var text: String
  var waiting: String? = nil
  var actions: GlaukaCardActions
  var body: some View {
    CardShell {
      HStack(spacing: 8) {
        Circle().fill(WidgetUI.amber).frame(width: 7, height: 7)
        Text(text.replacingOccurrences(of: " · Open", with: "")).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx2)
        if let waiting {
          Text(verbatim: waiting).font(WidgetUI.termMono()).foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
        }
        Spacer()
        Button("Open", action: actions.reopen).buttonStyle(.plain).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx)
        Button("Discard", action: actions.discard).buttonStyle(.plain).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
      .padding(.horizontal, GlaukaCardLayout.pad).frame(height: 30)
    }
  }
}

struct GlaukaSentenceLine: View {
  var text: String
  var settings: Bool
  var actions: GlaukaCardActions
  var body: some View {
    CardShell {
      HStack(spacing: 10) {
        Text(text).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx).lineLimit(2)
        Spacer(minLength: 6)
        if settings {
          Button("Open Settings", action: actions.openSettings).buttonStyle(.plain)
            .font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.cu)
        }
      }
      .padding(.horizontal, GlaukaCardLayout.pad).frame(minHeight: GlaukaCardLayout.lineHeight)
    }
  }
}

// MARK: - karta (03·2–03·6)

/// Prompt z podświetleniem zmienionych zakresów (3 s) i podkreśleniem fragmentów jak polecenie powłoki albo adres.
enum GlaukaPromptText {
  static func attributed(_ prompt: String, changed: [GlaukaTextRange], marks: [GlaukaTextRange],
                         highlight: Double = 1) -> AttributedString {
    var out = AttributedString(prompt)
    let u16 = prompt.utf16
    func range(_ r: GlaukaTextRange) -> Range<AttributedString.Index>? {
      guard r.end <= u16.count,
            let a = String.Index(u16.index(u16.startIndex, offsetBy: r.start), within: prompt),
            let b = String.Index(u16.index(u16.startIndex, offsetBy: r.end), within: prompt),
            let ra = AttributedString.Index(a, within: out), let rb = AttributedString.Index(b, within: out) else { return nil }
      return ra..<rb
    }
    for m in marks { if let r = range(m) { out[r].underlineStyle = .single } }
    for c in changed {
      if let r = range(c) {
        // Runda 3: jasne, nie pomarańczowe (makieta 03·4: rgba(242,236,229,.17)); gaśnie przez ostatnie 0,4 s.
        out[r].backgroundColor = WidgetUI.tx.opacity(GlaukaReplyStyle.highlightAlpha * highlight)
        out[r].foregroundColor = WidgetUI.tx
      }
    }
    return out
  }
}

private struct DotKey: PreferenceKey {
  static var defaultValue: [String: CGPoint] = [:]
  static func reduce(value: inout [String: CGPoint], nextValue: () -> [String: CGPoint]) {
    value.merge(nextValue()) { $1 }
  }
}

/// Wysokość rozszerzenia (wypustka jeździ po jego krawędzi).
private struct ExtHeightKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct GlaukaDraftCardView: View {
  /// Pierścień adresata (forma wspólna).
  static let ring = Color(.sRGB, red: 0x5B / 255, green: 0x89 / 255, blue: 1, opacity: 1)
  @ObservedObject var store: GlaukaCardStore
  var actions: GlaukaCardActions
  @State private var dots: [String: CGPoint] = [:]
  @State private var extHeight: CGFloat = 0
  @State private var extShown = false
  @FocusState private var editFocused: Bool

  private var card: GlaukaDraftCard { store.card }
  private var L: GlaukaExtensionLayout { store.ext }
  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Projekt 2026-11-18, Z2: dwa kształty w jednym oknie — lista pod wcięciem (szerokość rozłożonego widgetu)
  /// i rozszerzenie 340 pt obok niej z przerwą 12 pt (po lewej; bez miejsca — po prawej, lustrzanie).
  var body: some View {
    // Runda 3 / U2: powierzchnia zawsze po lewej; między nią a listą stoi postać (osobny panel), albo powierzchnia
    // schodzi pod postać. Linii i wypustki do adresata nie ma — adresata wskazuje wiersz adresata i pierścień w liście.
    ZStack(alignment: .topLeading) {
      extensionShape.offset(y: L.extensionTop)
      listShape.offset(x: L.listX)
    }
    .frame(width: L.windowWidth, alignment: .topLeading)
    .coordinateSpace(name: "card")
    .fixedSize(horizontal: false, vertical: true)
    .onPreferenceChange(DotKey.self) { dots = $0 }
    .onPreferenceChange(ExtHeightKey.self) { extHeight = $0 }
    .accessibilityElement(children: .contain)
  }

  // MARK: rozszerzenie (z lewej)

  private var extensionShape: some View {
    let p = extShown ? 1.0 : 0.0
    return VStack(alignment: .leading, spacing: 0) {
      header
      inputRow.padding(.top, 6)
      addresseeRow.padding(.top, 12)
      promptBox.padding(.top, 3)
      notices
      if let via = card.draft?.via {
        Text("via \(via)").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).padding(.top, 3)
          .accessibilityLabel("Drafted from \(via)'s advice")
      }
      footer.padding(.top, 9)
    }
    // Forma wspólna: czerń, promień 14 pt, bez obrysu, cień; odstępy 11 / 14 / 10 / 14 pt.
    .padding(.top, 11).padding(.horizontal, 14).padding(.bottom, 10)
    .frame(width: L.width, alignment: .topLeading)
    .frame(maxHeight: GlaukaExtensionLayout.maxExtensionHeight, alignment: .top)
    .fixedSize(horizontal: false, vertical: true)
    .background(GeometryReader { g in Color.clear.preference(key: ExtHeightKey.self, value: g.size.height) })
    .background(RoundedRectangle(cornerRadius: GlaukaExtensionLayout.radius, style: .continuous).fill(Color.black)
      .shadow(color: .black.opacity(0.22), radius: 14, y: 10))
    // Ruch: wysuwa się spod postaci 12 pt w lewo z przenikaniem 0,18 s; przy Reduce Motion samo przenikanie.
    .offset(x: -GlaukaExtensionMotion.offset(progress: p, reduceMotion: reduceMotion))
    .opacity(GlaukaExtensionMotion.opacity(progress: p))
    .onAppear {
      withAnimation(.easeInOut(duration: GlaukaExtensionMotion.seconds)) { extShown = true }
    }
    .accessibilitySortPriority(2)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Conversation with Glauka")
  }

  /// Znak w kolumnie 14 pt (forma wspólna).
  private func mark(_ t: String, _ c: Color, bold: Bool = false) -> some View {
    Text(verbatim: t).font(WidgetUI.mono(12, bold ? .semibold : .regular)).foregroundStyle(c)
      .frame(width: 14, alignment: .leading)
  }

  /// Wiersz adresata: nazwa półgrubo, strzałka listy, stan po prawej (22 pt).
  @ViewBuilder private var addresseeRow: some View {
    if let t = card.target {
      HStack(spacing: 4) {
        Text(t.name).font(WidgetUI.mono(12, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1).truncationMode(.middle)
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(WidgetUI.tx2)
        Spacer(minLength: 8)
        Circle().fill(dotColor(t)).frame(width: 6, height: 6)
        Text(GlaukaRowPresent.status(t)).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1).fixedSize()
      }
      .frame(height: 22)
      .accessibilityElement(children: .combine)
    }
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 10) {
      if GlaukaRowPresent.showsThumb(card.draft), let t = store.thumb { GlaukaThumb(image: t).padding(.top, 2) }
      Text(card.draft?.say ?? "").foregroundColor(WidgetUI.tx)
        .font(WidgetUI.mono(12)).lineSpacing(3).lineLimit(4).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 14)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous)
          .fill(WidgetUI.tx.opacity(GlaukaReplyStyle.highlightAlpha * card.highlightAlpha(now: store.now))))
    }
  }

  private var promptBox: some View {
    ScrollView(.vertical) {
      Group {
        if store.liveClock, card.highlightAlpha(now: store.now) > 0 {
          TimelineView(.animation) { ctx in promptText(now: ctx.date.timeIntervalSince1970 * 1000) }
        } else {
          promptText(now: store.now)
        }
      }
        .lineSpacing(3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.leading, 14)
        .padding(.bottom, card.versionLabel == nil ? 0 : 14)
        .overlay(alignment: .topLeading) { mark("›", WidgetUI.cu, bold: true) }
    }
    // Forma wspólna: prompt do 6 wierszy po 17 pt, bez ramki i tła; dłuższy przewija się w miejscu.
    .frame(maxHeight: 102)
    .fixedSize(horizontal: false, vertical: true)
    .overlay(alignment: .bottomTrailing) {
      if let v = card.versionLabel {
        Button(action: actions.undo) { versionText(v) }
          .buttonStyle(.plain).padding(.trailing, 8).padding(.bottom, 6)
      }
    }
  }

  @ViewBuilder private var notices: some View {
    if let n = card.draft?.noticeSentence {
      Text(n).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber).fixedSize(horizontal: false, vertical: true)
    }
    if let sim = card.draft?.similarSentence(now: Date().timeIntervalSince1970 * 1000) {
      Text(sim).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.tx2).lineLimit(2)
        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("glauka.card.similar")
    }
    if let f = card.draft?.flagSentence {
      Text(f).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.amber)
    } else if let h = GlaukaRowPresent.marksHint(card.draft) {
      Text(h).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
    }
  }

  /// [pole „Tell Glauka what to change”] [mikrofon] — pole na całą szerokość. Perspektywy tu nie ma: poprawka
  /// i wysyłka zawsze idą przez Glaukę (przełącznik działa tylko w kapsule przy sowie).
  private var inputRow: some View {
    HStack(spacing: 0) {
      mark("›", editFocused ? WidgetUI.cu : WidgetUI.dim, bold: editFocused)
      TextField("", text: Binding(get: { store.edit }, set: actions.setEdit))
        .textFieldStyle(.plain).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx)
        .accessibilityLabel("Tell Glauka what to change")
        .overlay(alignment: .leading) {
          if store.edit.isEmpty {
            Text("Tell Glauka what to change").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
              .lineLimit(1).fixedSize().allowsHitTesting(false)
          }
        }
        .focused($editFocused)
        // Enter w polu zamawia tylko poprawkę. Enter przy pustym polu należy do karty (`loopKey` → `enterKey` z jej
        // bezpiecznikami); pole samo nigdy nie wysyła.
        .onSubmit { if !GlaukaCardKey.noteEmpty(store.edit) { actions.revise(store.edit) } }
        .disabled(card.phase != .ready)
        .frame(maxWidth: .infinity, alignment: .leading)
      if card.phase == .revising {
        ProgressView().controlSize(.mini)
      }
      if store.editListening {
        GlaukaLevelsView(levels: [0.4, 0.8, 0.5], live: true, bars: 3).frame(width: 14, height: 12)
      }
    }
    .frame(height: 17)
  }

  private var slide: Animation? { reduceMotion ? nil : .easeInOut(duration: GlaukaDraftCard.jumpMs / 1000) }

  /// Prompt — najjaśniejszy tekst karty.
  private func promptText(now: Double) -> some View {
    Text(GlaukaPromptText.attributed(card.draft?.prompt ?? "", changed: card.highlighted(now: now),
                                     marks: card.draft?.marks ?? [], highlight: card.highlightAlpha(now: now)))
      .font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx)
  }

  // MARK: lista (pod wcięciem)

  private var listShape: some View {
    rows
      .padding(.bottom, 10)
      .frame(width: L.listWidth, alignment: .topLeading)
      .background(ListShell())
      .accessibilitySortPriority(1)
      .accessibilityElement(children: .contain)
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let d = card.draft, !d.rows.isEmpty {
        ScrollViewReader { proxy in
          ScrollView(.vertical, showsIndicators: d.rows.count > GlaukaCardLayout.maxVisibleRows) {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(d.rows, id: \.agentId) { r in row(r).id(r.agentId) }
            }
          }
          .frame(height: CGFloat(min(d.rows.count, GlaukaCardLayout.maxVisibleRows)) * GlaukaCardLayout.rowHeight
                 )
          .onAppear {
            guard let s = card.selected else { return }
            proxy.scrollTo(s, anchor: .bottom)
            DispatchQueue.main.async { proxy.scrollTo(s, anchor: .bottom) }
          }
          .onChange(of: card.selected) { _, s in
            if let s { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(s, anchor: .bottom) } }
          }
        }
      } else {
        Text(GlaukaLookPolicy.noAgents).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
          .padding(.top, 6).padding(.horizontal, 12)
      }
      if let n = GlaukaRowPresent.note(card: card) {
        Text(n).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(3).padding(.top, 6)
          .padding(.leading, GlaukaCardLayout.dotInset - GlaukaCardLayout.dot / 2 + GlaukaCardLayout.dot + 8).padding(.trailing, 12)
      }
    }
    .padding(.top, 6)
  }

  private var copyOnlyExtra: CGFloat {
    guard card.phase != .sending, let t = card.target else { return 0 }
    switch card.light(t) {
    case .unreachable, .gone, .waiting: return 22
    default: return 0
    }
  }

  private func dotView(_ r: GlaukaDraft.Row, isTarget: Bool) -> some View {
    Circle().fill(dotColor(r)).frame(width: 6, height: 6)
      .overlay(Circle().stroke(isTarget ? GlaukaDraftCardView.ring : .clear, lineWidth: 1.5).padding(-2.75))
      .background(GeometryReader { g in
        let f = g.frame(in: .named("card"))
        Color.clear.preference(key: DotKey.self, value: [r.agentId: CGPoint(x: f.midX, y: f.midY)])
      })
  }

  /// Forma wspólna (U2): wiersz 22 pt — kropka 6 pt 14 pt od krawędzi, nazwa półgrubo, stan po prawej; wszystko
  /// JetBrains Mono 12. Adresat ma pierścień `#5B89FF` 1,5 pt (2 pt od kropki). Wiersz nie rozwija się: stała wysokość.
  private func row(_ r: GlaukaDraft.Row) -> some View {
    let isTarget = card.selected == r.agentId
    let light = card.light(r)
    let dim = light == .unreachable || light == .gone
    return HStack(spacing: 8) {
      dotView(r, isTarget: isTarget)
      Text(r.name).font(WidgetUI.mono(12, .semibold))
        .foregroundStyle(dim ? WidgetUI.dim : WidgetUI.tx)
        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
      Spacer(minLength: 6)
      Text(GlaukaRowPresent.status(r)).font(WidgetUI.mono(12)).foregroundStyle(dim ? WidgetUI.dim : WidgetUI.tx2)
        .lineLimit(1).fixedSize()
    }
    .frame(height: GlaukaCardLayout.rowHeight)
    .padding(.leading, GlaukaExtensionLayout.dotInset - 3)
    .padding(.trailing, 14)
    .contentShape(Rectangle())
    .onTapGesture { actions.pick(r.agentId) }
    .help(r.reachText)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isTarget ? .isSelected : [])
  }

  private func sendButton(_ light: GlaukaSendLight) -> AnyView {
    let label: String
    var on = false
    var after: String?
    switch (card.phase, light) {
    case (.sending, _): label = "Sending…"
    // Karta z rozmowy przed kliknięciem (cicha albo z nową wersją): Enter jeszcze nie wysyła, więc pigułka nie obiecuje ↵.
    case (_, .ready): label = card.enterArmed ? "Send ↵" : "Send"; on = true
    case (_, .waiting): label = "Send"; after = "when it stops"
    default:
      // Nieosiągalny: aktywna pomarańczowa pigułka Copy i tekstowy „Open terminal” obok (lista ma teraz miejsce).
      return AnyView(HStack(spacing: 10) {
        Button(action: actions.copy) { pill("Copy ⌘C", on: true) }.buttonStyle(.plain)
        Button("Open terminal", action: actions.openTerminal).buttonStyle(.plain)
          .font(WidgetUI.sans(12, .medium)).foregroundStyle(WidgetUI.tx2).lineLimit(1).fixedSize()
      })
    }
    return AnyView(HStack(spacing: 10) {
      Button(action: actions.send) { pill(label, on: on) }
      .buttonStyle(.plain).disabled(!on)
      if let after { Text(after).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize() }
    })
  }

  private func pill(_ label: String, on: Bool, hpad: CGFloat = 12) -> some View {
    let parts = label.split(separator: " ", maxSplits: 1).map(String.init)
    let key = parts.count == 2 && (parts[1] == "↵" || parts[1] == "⌘C") ? parts[1] : nil
    return HStack(spacing: 6) {
      Text(key == nil ? label : parts[0]).font(WidgetUI.sans(13, .semibold)).foregroundStyle(on ? WidgetUI.cu : WidgetUI.dim)
      if let key { Text(key).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim) }
    }
    .lineLimit(1).fixedSize().padding(.horizontal, hpad).frame(height: 26)
    .overlay(RoundedRectangle(cornerRadius: 13, style: .circular)
      .strokeBorder(on ? GlaukaCardLayout.track : WidgetUI.line, lineWidth: 1))
  }

  private func reason(_ r: GlaukaDraft.Row, _ light: GlaukaSendLight) -> String {
    let why = card.draft?.to?.agentId == r.agentId ? (card.draft?.to?.reasonText ?? "") : "You picked it."
    switch light {
    case .ready: return why
    case .waiting: return why.isEmpty ? "working" : "\(why.trimmingCharacters(in: CharacterSet(charactersIn: "."))) · working"
    case .unreachable: return GlaukaRowPresent.shortReason(r)
    case .gone: return "It's gone."
    }
  }

  private func dotColor(_ r: GlaukaDraft.Row) -> Color { GlaukaRowPresent.hue(r, light: card.light(r)).color }

  private func phase(_ now: Double) -> CGFloat { CGFloat(now / 40).truncatingRemainder(dividingBy: 8) }

  private func bead(_ now: Double) -> Double? {
    guard card.phase == .sending else { return nil }
    return min(1, max(0, (now - card.phaseAt) / 600))
  }

  private var copyPillShown: Bool {
    guard card.phase != .sending, let t = card.target else { return false }
    switch card.light(t) {
    case .ready, .waiting: return false
    default: return true
    }
  }

  private func versionText(_ v: String) -> Text {
    let parts = v.split(separator: " ", maxSplits: 1).map(String.init)
    let head = Text(parts[0]).font(WidgetUI.mono(12, .semibold)).foregroundColor(WidgetUI.tx)
    guard parts.count == 2 else { return head }
    return head + Text(" " + parts[1]).font(WidgetUI.mono(12)).foregroundColor(WidgetUI.dim)
  }

  /// Linia klawiszy (forma wspólna): JetBrains Mono 11/16, klawisz 500 `tx`, słowo `tx2`, 16 pt między pozycjami;
  /// po prawej `⌘D speak` (znika poniżej 380 pt). Każda pozycja jest też przyciskiem. Sekret: jedno zdanie.
  private var footer: some View {
    let secret = card.draft?.flagSentence != nil
    return HStack(spacing: 16) {
      if secret {
        Text("secret in text · remove it to send").font(WidgetUI.termMono()).foregroundStyle(WidgetUI.red)
      } else if !card.enterArmed && !copyPillShown {
        // Karta z rozmowy przed kliknięciem: ↵ dopiero po kliknięciu karty; do tego czasu wysyła tylko klik w Send.
        key("click", "to arm", action: actions.wake)
        key("⌘C", "copy", action: actions.copy)
      } else {
        key("↵", copyPillShown ? "copy" : "send", action: copyPillShown ? actions.copy : actions.send)
        if !copyPillShown { key("⌘C", "copy", action: actions.copy) }
      }
      key("esc", nil, action: actions.escape)
      Spacer(minLength: 0)
      // W kolejce czekają kolejne szkice: dyskretnie, na końcu linii klawiszy (bez nowej ramki).
      if let w = card.waitingLabel {
        Text(verbatim: w).font(WidgetUI.termMono()).foregroundStyle(WidgetUI.dim).lineLimit(1).fixedSize()
          .accessibilityIdentifier("glauka.card.waiting")
      }
    }
    .frame(height: 16)
  }

  private func key(_ k: String, _ word: String?, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(verbatim: k).font(WidgetUI.termMono(.medium)).foregroundStyle(WidgetUI.tx)
        if let word { Text(verbatim: word).font(WidgetUI.termMono()).foregroundStyle(WidgetUI.tx2) }
      }
      .fixedSize()
    }
    .buttonStyle(.plain)
    .accessibilityLabel(word.map { "\($0) \(k)" } ?? k)
  }
}

/// Skorupa listy pod wcięciem: płaska góra przyklejona do skorupy widgetu (zaokrąglona pod garbem), dół 18 pt.
private struct ListShell: View {
  @Environment(\.glaukaCardTopRadius) private var top
  var body: some View {
    UnevenRoundedRectangle(cornerRadii: .init(topLeading: top, bottomLeading: 18, bottomTrailing: 18, topTrailing: top))
      .fill(WidgetUI.shell)
  }
}

/// Bez widgetu przy wcięciu: dymek z promptem i Copy (Send z tego miejsca poza etapem 1).
struct GlaukaDraftBubble: View {
  @ObservedObject var store: GlaukaCardStore
  var actions: GlaukaCardActions
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(store.card.draft?.say ?? "").font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.tx)
      ScrollView { Text(store.card.draft?.prompt ?? "").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2)
        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
        .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
      HStack { Spacer()
        Button("Copy", action: actions.copy).buttonStyle(.plain).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.cu)
        Button("Close", action: actions.escape).buttonStyle(.plain).font(WidgetUI.sans(12)).foregroundStyle(WidgetUI.dim)
      }
    }
    .padding(14).frame(width: 340)
    .background(RoundedRectangle(cornerRadius: 14).fill(WidgetUI.shell))
  }
}

// MARK: - panel pod wcięciem

final class GlaukaCardHostingView: NSHostingView<GlaukaCardRoot> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Panel nieaktywujący pod skorupą widgetu (poziom skorupy; kluczowy tylko dla pola poprawki i klawiszy karty).
final class GlaukaCardPanel: NSPanel {
  let host: GlaukaCardHostingView

  init(root: GlaukaCardRoot) {
    host = GlaukaCardHostingView(rootView: root)
    super.init(contentRect: NSRect(x: 0, y: 0, width: GlaukaCardLayout.width, height: 60),
               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    isMovable = false
    // Z1 (2026-11-18): widoczna na zrzutach i nagraniach; ustawienie prywatności przywraca `.none` (`GlaukaShareGuard`).
    sharingType = .readOnly
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    contentView = host
    level = NotchPanel.level
    GlaukaShareGuard.shared.register(self, as: .card)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  /// Z2: klawiatura przez całą pętlę Look; po jej zamknięciu (linia odłożona, zdanie) panel ją oddaje, nie znikając.
  func syncKey(_ wanted: Bool) {
    if wanted, !isKeyWindow { makeKey() }
    if !wanted, isKeyWindow { orderOut(nil); stageFrontRegardless() }
  }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  /// Pod skorupą `shell` (punkty ekranu): środek na wcięciu, góra pod garbem Glauki (`below` = wystająca część
  /// przycisku, STYK runda 3). Bez skorupy: przy `near` (sowa). Położenie skokiem tylko przy otwarciu; potem każda
  /// zmiana (skorupa, wysokość treści) ruchem 0,18 s — karta nie podskakuje w trakcie edycji szkicu.
  /// `ext` = karta szkicu jako rozszerzenie: okno ma szerokość listy + przerwy + rozszerzenia, a środek LISTY stoi
  /// na środku wcięcia (`GlaukaExtensionLayout.windowX`).
  func place(under shell: CGRect?, below: CGFloat = 0, near: CGPoint?, ext: GlaukaExtensionLayout? = nil) {
    host.layoutSubtreeIfNeeded()
    let size = host.fittingSize
    let h = min(max(size.height, 30), GlaukaCardLayout.maxHeight + 60)
    let w = max(size.width, 200)
    let top: CGFloat
    let x: CGFloat
    if let s = shell {
      top = WidgetGlaukaYield.cardTop(shellMinY: s.minY, below: below)
      x = ext.map { $0.windowX(notchMidX: s.midX) } ?? s.midX - w / 2
    } else if let n = near {
      top = n.y - 8
      x = n.x - w / 2
    } else {
      let f = NSScreen.main?.visibleFrame ?? .zero
      top = f.maxY
      x = f.midX - w / 2
    }
    let target = NSRect(x: x, y: top - h, width: w, height: h)
    let opening = !isVisible
    let move = WidgetGlaukaYield.move(opening: opening, oldTop: opening ? nil : frame.maxY, newTop: top)
    if move == .jump || (move == .stay && frame.size == target.size) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      if frame != target { setFrame(target, display: true) }
    } else {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = WidgetGlaukaYield.moveSeconds
        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animator().setFrame(target, display: true)
      }
    }
  }
}
