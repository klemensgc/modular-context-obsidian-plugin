// Rozmowa z Glauką albo doradcą na JEDNEJ czarnej powierzchni po lewej stronie
// postaci. Bez ramek w środku i bez dymków: wiersz adresata (kropka i słowo stanu po prawej), cała rozmowa w jednym
// przewijanym widoku (najnowsza wymiana na dole), wiersz pytania
// — wszystko JetBrains Mono 12/17; znak `›` w miedzi (w nagraniu fala), linia klawiszy (11) osobno dla każdego stanu
// (`GlaukaSurface.keys`). Najwyżej 320 pt: rozmowa i szkice przewijają się, wiersz adresata i linia klawiszy stoją.
// Każda pozycja linii klawiszy jest też przyciskiem; ⌘D mówi, ⌘N zaczyna nową rozmowę, esc zamyka.
// Miejsce i szerokość liczy `GlaukaSurface.fit` (MOCore); nigdy po prawej stronie postaci.
import AppKit
import MOCore
import SwiftUI

/// Styl powierzchni z wartości wspólnych (`SurfaceTokens`, `Widget/Surface/`).
enum GlaukaSurfaceStyle {
  static let fill = SurfaceUI.fill
  static let pad = SurfaceUI.insets
  static let column = SurfaceTokens.signColumn
  static func shape() -> RoundedRectangle { SurfaceUI.shape() }
}

struct GlaukaConversationSurface: View {
  /// Podpowiedź plakietki modelu: droga z nazw paska Ustawień i sekcji (Models to sekcja strony Agents).
  static let modelHelp = "For this chat. Settings › " + SettingsSection.models.page.title + " › " + SettingsSection.models.title
    + " sets the usual model."
  let conversation: GlaukaConversation
  var levels: [Double] = []
  var heard: String?
  var speaking = false
  var now: Double = 0
  /// Kto odpowiada (Glauka albo nazwa doradcy).
  var addressee = "Glauka"
  var advisor = false
  var width: CGFloat = GlaukaSurface.maxWidth
  let actions: GlaukaPetActions
  var picker: GlaukaPerspectivePicker?
  /// Pętla Look / szkicu (W8, W9): gdy trwa, jej wiersze stoją w miejscu wiersza pytania i linii klawiszy.
  var loop: GlaukaCardStore?
  var loopActions = GlaukaCardActions()
  var lookKey = ""
  /// Stan początkowy fokusu odnośnika (uprząż kadrów); w aplikacji zmienia go klawiatura z pola pytania.
  var initialLinkFocus: Int?
  /// Fokus ma lista po prawej: wiersz pytania bez miedzianego znaku.
  @Environment(\.surfaceFocusElsewhere) private var elsewhere
  /// Odnośnik pod najnowszą odpowiedzią z fokusem (`↑` z pustego pola); nil = fokus w polu.
  @State private var linkFocus: Int?

  private var c: GlaukaConversation { conversation }
  private var state: GlaukaSurface.State {
    GlaukaSurface.state(phase: c.phase, hasExchanges: GlaukaReplyBubble.hasContent(c), advisor: advisor)
  }

  private var looping: Bool { loop.map(GlaukaLoopRows.active) ?? false }

  var body: some View {
    VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
      addresseeRow
      if let loop, looping {
        SurfaceScroll(cap: GlaukaSurface.scrollCap + SurfaceTokens.keyLineHeight + SurfaceTokens.keyLineTop) {
          VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
            history
            if GlaukaReplyBubble.hasContent(c) { reply }
            GlaukaLoopRows(store: loop, actions: loopActions, lookKey: lookKey, advisor: advisor ? addressee : nil,
                           width: width)
          }
        }
      } else {
        // Cała rozmowa w jednym przewijanym widoku: wcześniejsze wymiany, bieżąca odpowiedź z akcjami, pod nią pole.
        SurfaceScroll(cap: GlaukaSurface.scrollCap) {
          VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
            history
            if GlaukaReplyBubble.hasContent(c) { reply }
            askRow
          }
        }
        keyLine.padding(.top, 3)
      }
    }
    .padding(GlaukaSurfaceStyle.pad)
    .frame(width: width, alignment: .leading)
    .frame(maxHeight: GlaukaSurface.maxHeight, alignment: .top)
    .background(GlaukaSurfaceStyle.shape().fill(GlaukaSurfaceStyle.fill))
    .background(shortcuts)
    .onAppear { linkFocus = initialLinkFocus }
    .onChange(of: c.exchanges.count) { _, _ in linkFocus = nil }
    .onChange(of: c.phase) { _, p in if p == .thinking || p == .recording { linkFocus = nil } }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Conversation with \(addressee)")
  }

  /// Odnośniki najnowszej odpowiedzi (w przeglądaniu starszej wymiany klawiatura ich nie rusza).
  private var links: [GlaukaLink] { c.browsing ? [] : c.links }

  /// Klawisz pola pytania przy odnośnikach (`GlaukaLinks.route`); nieobsłużony idzie do pola.
  private func linkKey(_ k: GlaukaLinks.Key, isRepeat: Bool) -> Bool {
    let r = GlaukaLinks.route(k, focus: linkFocus, links: links, draftEmpty: c.draft.isEmpty, isRepeat: isRepeat)
    linkFocus = r.focus
    if case let .open(l) = r.action { actions.openLink(l) }
    return r.handled
  }

  /// Wcześniejsze wymiany wątku (najstarsza na górze), bez akcji.
  private var history: some View {
    ForEach(Array(c.history.enumerated()), id: \.offset) { i, ex in
      GlaukaExchangeRows(exchange: ex, now: now, open: actions.openLink, underNotch: c.underNotch(at: i, cardDraftId: notchDraftId))
    }
  }

  /// Szkic, który karta pod wcięciem teraz pokazuje albo trzyma odłożony.
  private var notchDraftId: String? { loop?.card.notchDraftId }

  private var reply: some View {
    GlaukaReplyBubble(conversation: c, actions: actions, speaking: speaking, heard: heard, levels: levels, now: now,
                      embedded: true, linkFocus: c.browsing ? nil : linkFocus, notchDraftId: notchDraftId)
  }

  // MARK: wiersz adresata

  private var addresseeState: (word: String, dot: WidgetTabState) {
    GlaukaSurface.addresseeState(phase: c.phase, speaking: speaking)
  }

  /// Jak znak zachęty: nazwa po lewej, kropka w kolorze stanu i słowo stanu po prawej, potem głośnik i ×.
  private var addresseeRow: some View {
    GlaukaAddresseeRow(name: addressee, state: addresseeState, muted: c.muted, speaking: speaking,
                       onMute: actions.toggleMute, onClose: actions.close) {
      // Plakietka modelu wątku: zwykłe słowa, bez ramki i tła; nie jest przyciskiem.
      if let b = c.modelBadge {
        Text(verbatim: b).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
          .padding(.leading, SurfaceTokens.dotToName - 6)
          .help(GlaukaConversationSurface.modelHelp)
      }
    }
  }

  // MARK: wiersz pytania

  @ViewBuilder private var askRow: some View {
    switch c.phase {
    case .typing, .recording:
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        if c.phase != .recording {
          // Fokus ma lista po prawej: znak bez miedzi (fokus jednej powierzchni naraz).
          Text(verbatim: "›").font(WidgetUI.mono(12, .semibold)).foregroundStyle(elsewhere ? WidgetUI.dim : WidgetUI.cu)
            .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
        }
        GlaukaInputCapsule(conversation: c, levels: levels, heard: heard, actions: actions, picker: picker, embedded: true,
                           linkKey: links.isEmpty || c.phase != .typing ? nil : { k, rep in linkKey(k, isRepeat: rep) })
      }
    case .thinking, .transcribing:
      EmptyView()   // w czasie czekania wiersza pytania nie ma (wraca z odpowiedzią)
    default:
      Button(action: actions.pencil) {
        HStack(spacing: 0) {
          Text(verbatim: "›").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
            .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
          Text(verbatim: picker?.fieldHint(base: c.prompt) ?? c.prompt).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
            .lineLimit(1)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Write")
    }
  }

  // MARK: linia klawiszy

  /// Odnośnik z fokusem, prośba o odczyt albo zwykła linia stanu rozmowy.
  private var keyLine: some View {
    if let f = linkFocus, links.indices.contains(f) { return GlaukaKeyLineView(line: GlaukaLinks.keys(links[f]), width: width, run: run) }
    if c.pendingRead != nil { return GlaukaKeyLineView(line: GlaukaLinks.readKeys, width: width, run: run) }
    let k = GlaukaSurface.keys(state)
    return GlaukaKeyLineView(line: GlaukaKeyLine(k.left, k.right), width: width, run: run)
  }

  private func run(_ k: GlaukaSurface.Key) {
    let isRepeat = KeyGesture.isRepeat
    if let f = linkFocus, links.indices.contains(f) {
      switch k.key {
      case "↵": _ = linkKey(.enter, isRepeat: isRepeat); return
      case "↑↓": _ = linkKey(.down, isRepeat: isRepeat); return
      case "esc": _ = linkKey(.escape, isRepeat: isRepeat); return
      default: break
      }
    }
    // Prośba o odczyt: czyta tylko `⌘↵` (nie powtórzenie) albo klik w `read once`; `no` odmawia.
    if let ask = c.pendingRead, k.key != "⌘D", k.key != "esc" {
      switch GlaukaLinks.readRoute(k, isRepeat: isRepeat) {
      case .read: actions.approveRead(ask.request)
      case .deny: actions.denyRead(ask.request)
      case .none: break
      }
      return
    }
    switch GlaukaSurface.route(k.key, state: state) {
    case .submit: actions.submit()
    case .talk: actions.talk()
    case .newChat: actions.newChat()
    case .stop: actions.stop()
    case .close: actions.close()
    case .write: actions.pencil()
    }
  }

  /// Skróty działające także wtedy, gdy prawa część linii klawiszy jest schowana.
  private var shortcuts: some View {
    ZStack {
      Button("", action: actions.talk).keyboardShortcut("d", modifiers: .command)
      Button("", action: actions.newChat).keyboardShortcut("n", modifiers: .command)
      // Zgoda na odczyt pliku z karty prośby: `⌘↵`, nigdy sam `↵` i nigdy powtórzenie przytrzymanego klawisza. Gdy
      // powierzchnię zajmuje szkic (Look), linii klawiszy prośby nie widać, więc skrót też nie działa.
      Button("") { run(.init("⌘↵", "read once")) }.keyboardShortcut(.return, modifiers: .command)
        .disabled(c.pendingRead == nil || looping)
      // Esc bez pola tekstowego (czekanie na odpowiedź): ta sama trasa co pozycja `esc` linii klawiszy.
      Button("") { if !KeyGesture.isRepeat { run(.init("esc", "")) } }.keyboardShortcut(.cancelAction)
        .disabled(state != .waiting)
    }
    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }
}

/// Zdanie Glauki bez rozmowy, na tej samej czarnej powierzchni po lewej (bez dymka i obrysu).
struct GlaukaSaysBubble: View {
  let text: String
  var width: CGFloat = GlaukaSurface.maxWidth

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "Glauka").font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
        .padding(.trailing, 8)
      Text(verbatim: text)
        .font(SurfaceUI.body())
        .foregroundStyle(SurfaceUI.text)
        .lineSpacing(SurfaceUI.bodyLineSpacing)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(GlaukaSurfaceStyle.pad)
    .frame(width: width, alignment: .leading)
    .background(GlaukaSurfaceStyle.shape().fill(GlaukaSurfaceStyle.fill))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Glauka: \(text)")
  }
}

/// Wiersz adresata wspólny dla każdej lewej powierzchni (rozmowa, odpowiedź ze szkicami): nazwa jak znak zachęty,
/// opcjonalne elementy obok nazwy, kropka w kolorze stanu i słowo stanu po prawej, głośnik i ×.
struct GlaukaAddresseeRow<Lead: View>: View {
  let name: String
  let state: (word: String, dot: WidgetTabState)
  var muted = false
  var speaking = false
  var onMute: () -> Void = {}
  var onClose: () -> Void = {}
  @ViewBuilder var lead: Lead

  var body: some View {
    HStack(spacing: 6) {
      SurfaceName(text: name)
      lead
      Spacer(minLength: SurfaceTokens.dotToName)
      HStack(spacing: SurfaceTokens.dotToName - 2) {
        SurfaceDot(color: SurfaceUI.dot(state.dot))
        Text(verbatim: state.word).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
      }
      .accessibilityElement(children: .ignore).accessibilityLabel("\(name): \(state.word)")
      Button(action: onMute) {
        GlaukaSpeakerGlyph(muted: muted, active: speaking).frame(width: 14, height: 12)
          .frame(width: 20, height: 16).contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(muted ? "Unmute" : "Mute").accessibilityLabel(muted ? "Unmute" : "Mute")
      Button(action: onClose) {
        Text(verbatim: "×").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).frame(width: 16, height: 16)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
    }
    .frame(height: SurfaceTokens.rowHeight)
  }
}

extension GlaukaAddresseeRow where Lead == EmptyView {
  init(name: String, state: (word: String, dot: WidgetTabState), muted: Bool = false, speaking: Bool = false,
       onMute: @escaping () -> Void = {}, onClose: @escaping () -> Void = {}) {
    self.init(name: name, state: state, muted: muted, speaking: speaking, onMute: onMute, onClose: onClose) { EmptyView() }
  }
}

// MARK: - szkic do agenta na innym Twoim Macu

/// Czy zdarzenie, które aplikacja właśnie obsługuje, jest powtórzeniem przytrzymanego klawisza. Klik i każde inne
/// zdarzenie nie są powtórzeniem (`isARepeat` wolno czytać tylko przy zdarzeniu klawisza).
enum KeyGesture {
  static var isRepeat: Bool {
    guard let e = NSApp.currentEvent, e.type == .keyDown || e.type == .keyUp else { return false }
    return e.isARepeat
  }
}

/// Gesty szkicu do agenta na innym Macu; wykonuje je `OwnDesk` przez `OwnDraftStore`. `↵`, `⌘↵` i `esc` niosą
/// `KeyGesture.isRepeat`: powtórzenie przytrzymanego klawisza nie jest gestem.
struct OwnDraftActions {
  var type: (String) -> Void = { _ in }
  var enter: (_ isRepeat: Bool) -> Void = { _ in }
  var sendAsShown: (_ isRepeat: Bool) -> Void = { _ in }
  var escape: (_ isRepeat: Bool) -> Void = { _ in }
  /// Fokus klawiatury na szkicu (true) albo gdzie indziej; powrót przy masce pokazuje ją na nowo.
  var focus: (Bool) -> Void = { _ in }
  var copy: () -> Void = {}
  var speak: () -> Void = {}
  /// `⇥ Glauka` bez rozmowy obok: otwiera wiersz pytania do Glauki.
  var glauka: () -> Void = {}
  /// Linie po `↵` zostają w rozmowie do zamknięcia powierzchni.
  var dismiss: () -> Void = {}
  /// Klik w wiersz adresata: lista agentów tamtego Maca po prawej, z fokusem.
  var list: () -> Void = {}
}

/// Wiersz adresata, prompt i (przy masce) dwie linie pod nim. Linię klawiszy rysuje powierzchnia, która go niesie.
/// Szkic stoi zawsze po lewej stronie postaci, nigdy na prawej powierzchni.
struct GlaukaOwnDraftRows: View {
  let draft: OwnDraft
  var width: CGFloat = GlaukaSurface.maxWidth
  /// Fokus w prompcie (drugi szkic albo wiersz pytania do Glauki go zabierają).
  var focused = true
  let actions: OwnDraftActions
  @FocusState private var field: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      addresseeRow
      prompt
      if let leaves = draft.leavesLine {
        SurfaceSignRow(sign: "→", text: leaves, tone: SurfaceUI.waiting, signTone: SurfaceUI.waiting)
        Text(verbatim: OwnDraft.enterAlone).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
          .padding(.leading, SurfaceTokens.signColumn)
      }
    }
    .onAppear { focusField(focused && draft.phase == .editing) }
    .onChange(of: focused) { _, f in focusField(f && draft.phase == .editing) }
    .onChange(of: draft.phase) { _, p in focusField(focused && p == .editing) }
  }

  /// Fokus w prompcie z kursorem na końcu tekstu: pole tekstowe zaznacza przy fokusie całość, a wtedy pierwszy
  /// wpisany znak zastąpiłby cały prompt.
  private func focusField(_ on: Bool) {
    field = on
    guard on else { return }
    let text = draft.text
    DispatchQueue.main.async {
      for w in NSApp.windows {
        guard let ed = w.firstResponder as? NSTextView, ed.isFieldEditor, ed.string == text else { continue }
        ed.setSelectedRange(NSRange(location: (ed.string as NSString).length, length: 0))
      }
    }
  }

  /// `mini › Deploy ⌄`, po prawej kropka w kolorze stanu i słowo. Przy uśpionym Macu nazwa Maca jest przygaszona.
  private var addresseeRow: some View {
    let r = draft.reach
    let cut = SurfaceYield.addressee(mac: draft.addressee.mac, agent: draft.addressee.agent, state: r.word, width: width)
    return SurfaceTitleRow {
      // Nazwy ze strzałką są przyciskiem: lista agentów tamtego Maca po prawej (wybór innego adresata).
      Button { actions.list() } label: {
        HStack(spacing: SurfaceTokens.nameGap) {
          HStack(spacing: 0) {
            Text(verbatim: cut.mac ?? "").font(SurfaceUI.body(.semibold))
              .foregroundStyle(r == .asleep ? SurfaceUI.value : SurfaceUI.text)
            Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
            Text(verbatim: cut.agent).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
          }
          .lineLimit(1)
          SurfaceChevron()
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    } trailing: {
      HStack(spacing: SurfaceTokens.dotToName) {
        if let d = r.dot { SurfaceDot(color: SurfaceUI.dot(d)) }
        Text(verbatim: r.word).font(SurfaceUI.body())
          .foregroundStyle(r == .ownOff ? SurfaceUI.failed : SurfaceUI.value).lineLimit(1).fixedSize()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Draft for \(draft.addressee.agent) on \(draft.addressee.mac): \(r.word)")
  }

  /// Prompt: w pisaniu pole z kursorem; po `↵` tekst z podkreśleniem wartości, które usługa zamaskowała
  /// (silny sekret czerwony, maska bursztynowa). Klik w tekst wraca do pisania.
  @ViewBuilder private var prompt: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "›").font(SurfaceUI.body(.semibold)).foregroundStyle(focused ? SurfaceUI.working : SurfaceUI.muted)
        .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      if draft.phase == .editing || draft.phase == .couldNotSend {
        TextField("", text: Binding(get: { draft.text }, set: { actions.type($0) }), axis: .vertical)
          .textFieldStyle(.plain).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text)
          .lineLimit(1...6).lineSpacing(SurfaceUI.bodyLineSpacing)
          .focused($field)
          .onSubmit { actions.enter(KeyGesture.isRepeat) }
          .accessibilityLabel("Prompt for \(draft.addressee.agent)")
      } else {
        marked.font(SurfaceUI.body()).lineSpacing(SurfaceUI.bodyLineSpacing)
          .fixedSize(horizontal: false, vertical: true).lineLimit(6)
          .contentShape(Rectangle())
          .onTapGesture { if draft.phase != .checking { actions.escape(KeyGesture.isRepeat) } }
      }
    }
  }

  /// Podkreślenie w barwie maski (bursztyn) albo silnego sekretu (czerwień, wtedy czerwony też tekst fragmentu).
  /// Barwa podkreślenia przez `Text.underline(_:color:)` na kawałkach z MOCore (`OwnDraft.promptPieces`).
  private var marked: Text {
    let blocked = draft.phase == .blocked
    let tone = blocked ? SurfaceUI.failed : SurfaceUI.waiting
    return draft.promptPieces.reduce(Text(verbatim: "")) { t, p in
      p.marked
        ? t + Text(verbatim: p.text).foregroundColor(blocked ? tone : SurfaceUI.text).underline(true, color: tone)
        : t + Text(verbatim: p.text).foregroundColor(SurfaceUI.text)
    }
  }
}

/// Linia po `↵` w rozmowie: `✓ mini › Deploy typed · 14:02`; nazwy 600, słowo w kolorze zwykłej wartości. Klik
/// otwiera podgląd pracy po prawej.
struct GlaukaOwnLineRow: View {
  let line: OwnLine

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Group {
        // Coś trwa: kropka 6 pt w miedzi, jak kropka stanu (znak tekstowy przychodziłby z kroju zastępczego).
        if line.mark == .dot { SurfaceDot(color: markColor) } else {
          Text(verbatim: line.mark.rawValue).font(SurfaceUI.body()).foregroundStyle(markColor)
        }
      }
      .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      (Text(verbatim: line.addressee.mac).fontWeight(.semibold).foregroundColor(SurfaceUI.text)
        + Text(verbatim: " › ").foregroundColor(SurfaceUI.muted)
        + Text(verbatim: line.addressee.agent).fontWeight(.semibold).foregroundColor(SurfaceUI.text)
        + Text(verbatim: " " + line.word).foregroundColor(SurfaceUI.value))
        .font(SurfaceUI.body()).lineLimit(1).truncationMode(.middle)
    }
    .contentShape(Rectangle())
    // Linia z numerem zadania otwiera po prawej podgląd pracy tamtego agenta (fokus przechodzi na podgląd).
    .onTapGesture { if line.taskId != nil { RightSurfaceController.shared.showLive(line: line.id) } }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(line.text)
    .accessibilityAddTraits(line.taskId != nil ? .isButton : [])
  }

  private var markColor: Color {
    switch line.tone {
    case .value: return SurfaceUI.confirmation
    case .working: return SurfaceUI.working
    case .failed: return SurfaceUI.failed
    // Wynik wysyłki nieznany (`may have reached mini`): kropka przygaszona, nic tu nie trwa ani się nie skończyło.
    case .muted: return SurfaceUI.muted
    }
  }
}

/// Szkic do agenta na innym Macu bez odpowiedzi Glauki obok (wybór z listy, `↵ send another`): ta sama czarna
/// powierzchnia po lewej, wiersz adresata jako pierwszy wiersz, linia klawiszy ze stanu szkicu.
struct GlaukaOwnDraftSurface: View {
  let draft: OwnDraft?
  var lines: [OwnLine] = []
  var width: CGFloat = GlaukaSurface.maxWidth
  let actions: OwnDraftActions
  /// Fokus ma lista po prawej: prompt bez kursora, linia klawiszy przygaszona.
  @Environment(\.surfaceFocusElsewhere) private var elsewhere

  var body: some View {
    VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
      if !lines.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(lines, id: \.id) { GlaukaOwnLineRow(line: $0) }
        }
      }
      if let d = draft {
        GlaukaOwnDraftRows(draft: d, width: width, focused: !elsewhere, actions: actions)
      }
      GlaukaKeyLineView(line: keys, width: width, yields: true, run: run).padding(.top, SurfaceTokens.keyLineLift)
    }
    .padding(GlaukaSurfaceStyle.pad)
    .frame(width: width, alignment: .leading)
    .background(GlaukaSurfaceStyle.shape().fill(GlaukaSurfaceStyle.fill))
    .background(GlaukaOwnShortcuts(draft: draft, actions: actions))
    .onAppear { actions.focus(true) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Draft for another Mac")
  }

  private var keys: GlaukaKeyLine { draft?.keys() ?? GlaukaKeyLine([.init("esc", "")]) }

  private func run(_ k: GlaukaSurface.Key) { GlaukaOwnShortcuts.run(k, hasDraft: draft != nil, actions) }
}

/// Skróty szkicu działające także wtedy, gdy ich pozycja ustąpiła z linii klawiszy. Skrót i klik w pozycję linii
/// klawiszy idą jedną trasą (`GlaukaReplyRows.ownSurfaceRoute`, testy w MOCore): powtórzenie przytrzymanego klawisza
/// nic nie robi, jak w panelu (`MPKeyRoute`).
struct GlaukaOwnShortcuts: View {
  let draft: OwnDraft?
  let actions: OwnDraftActions

  var body: some View {
    ZStack {
      Button("") { press("esc") }.keyboardShortcut(.cancelAction)
      Button("") { press("⌘↵") }.keyboardShortcut(.return, modifiers: .command)
        .disabled(draft?.phase != .masked)
      Button("") { press("⌘C") }.keyboardShortcut("c", modifiers: .command)
        .disabled(draft == nil || draft?.phase == .editing)
      Button("") { press("⌘D") }.keyboardShortcut("d", modifiers: .command)
    }
    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }

  private func press(_ key: String) { GlaukaOwnShortcuts.run(.init(key, ""), hasDraft: draft != nil, actions) }

  /// Skrót albo klik w pozycję linii klawiszy szkicu. Zdanie stanu w miejscu klawisza nie jest przyciskiem.
  static func run(_ k: GlaukaSurface.Key, hasDraft: Bool, _ a: OwnDraftActions) {
    let isRepeat = KeyGesture.isRepeat
    switch GlaukaReplyRows.ownSurfaceRoute(k, hasDraft: hasDraft, isRepeat: isRepeat) {
    case .own(.enter): a.enter(isRepeat)
    case .own(.sendAsShown): a.sendAsShown(isRepeat)
    case .own(.copy): a.copy()
    case .own(.speak): a.speak()
    case .own(.glauka): a.glauka()
    case .own(.escape): a.escape(isRepeat)
    case .dismiss: a.dismiss()
    case .none: break
    }
  }
}
