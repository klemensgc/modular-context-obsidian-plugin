// Lewa powierzchnia Glauki (W8–W11): wiersz Look, wiersz „Thinking…”, kilka szkiców naraz i odpowiedź z cofnięciem
// jako wiersze rozmowy na tej samej czarnej powierzchni co rozmowa. Bez ramek w środku, bez dymków i bez obrysów.
// Linia klawiszy: lewa część i pozycja poboczna dosunięta do prawej; każda pozycja jest też przyciskiem
// (odrzucenie i usuwanie zostają klikalne, skrót stoi obok). Logika i teksty: `GlaukaLeftRows.swift` w MOCore.
import MOCore
import SwiftUI

/// Jedna linia klawiszy lewej powierzchni.
struct GlaukaKeyLineView: View {
  let line: GlaukaKeyLine
  var width: CGFloat = GlaukaSurface.maxWidth
  /// Powierzchnia niesie szkic do agenta na innym Macu: linia przycięta jedną regułą (`SurfaceYield.keyLine`),
  /// najpierw pozycje poboczne, potem `⌘C`, `⇥`, na końcu nazwa przy `↵`. Bez szkicu linia jak przedtem.
  var yields = false
  let run: (GlaukaSurface.Key) -> Void

  /// Wspólna linia klawiszy (`SurfaceKeyLine`); klawisze, których nie widać, działają dalej.
  var body: some View {
    let s = line.shown(width: width, yields: yields)
    // Linia przycięta jedną regułą (`yields`, tylko przy szkicu do innego Maca) liczy jeden odstęp przed częścią
    // poboczną; bez tego karta Glauki rysuje linię jak przedtem.
    SurfaceKeyLine(line: s.line, showsRight: s.showsRight, singleGap: yields, run: run)
  }
}

/// Miniatura zrzutu 24 × 15 pt, bez obrysu.
struct GlaukaSmallThumb: View {
  var image: CGImage?
  var body: some View {
    Group {
      if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) } else { WidgetUI.card }
    }
    .frame(width: 24, height: 15)
    .clipShape(RoundedRectangle(cornerRadius: 2))
  }
}

/// Fala w kolumnie znaku: trzy słupki 2 pt w miedzi.
struct GlaukaColumnWave: View {
  var levels: [Double]
  var body: some View {
    HStack(spacing: 1.5) {
      ForEach(0..<3, id: \.self) { i in
        let v = i < levels.count ? levels[levels.count - 1 - i] : 0.25
        Capsule().fill(WidgetUI.cu).frame(width: 2, height: max(4, CGFloat(min(1, v)) * 12))
      }
    }
    .frame(width: GlaukaSurfaceStyle.column, height: 12, alignment: .leading)
  }
}

// MARK: - W8 Look i W9 Thinking w miejscu wiersza pytania

/// Wiersze pętli Look/szkicu, które zastępują wiersz pytania i linię klawiszy rozmowy.
struct GlaukaLoopRows: View {
  @ObservedObject var store: GlaukaCardStore
  let actions: GlaukaCardActions
  var lookKey: String = ""
  var advisor: String?
  var width: CGFloat = GlaukaSurface.maxWidth

  static func active(_ s: GlaukaCardStore) -> Bool { s.look.active || s.card.phase == .thinking }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      rows
      GlaukaKeyLineView(line: keys, width: width, run: run).padding(.top, 3)
    }
  }

  private var keys: GlaukaKeyLine {
    if store.look.active { return GlaukaLookRow.keys(phase: store.look.phase, lookKey: lookKey) }
    return GlaukaThinkingRow.keys
  }

  @ViewBuilder private var rows: some View {
    if store.look.active, case .askingSecret = store.look.phase {
      sentWords
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: GlaukaLookPolicy.secretQuestion).foregroundStyle(WidgetUI.tx)
        Text(verbatim: GlaukaLookPolicy.secretNote).foregroundStyle(WidgetUI.tx2)
      }
      .font(WidgetUI.mono(12)).fixedSize(horizontal: false, vertical: true)
      .padding(.leading, GlaukaSurfaceStyle.column).padding(.top, 6)
    } else if store.look.active, store.look.phase != .sent {
      lookRow
    } else {
      // Po wysłaniu: Twoje słowa z miniaturą w rozmowie, pod nimi „Looking…” albo „Thinking…”.
      sentWords
      Text(verbatim: waitingLine).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
        .padding(.leading, GlaukaSurfaceStyle.column)
    }
  }

  private var waitingLine: String {
    if store.thumb != nil || store.look.active { return GlaukaLookRow.looking(advisor: advisor) }
    return GlaukaThinkingRow.text(since: store.card.phaseAt, now: store.now)
  }

  private var lookRow: some View {
    let w = GlaukaLookRow.words(phase: store.look.phase, heard: store.heard, livePartials: store.look.livePartials,
                                spoke: store.look.lastVoiceAt != nil)
    return HStack(alignment: .center, spacing: 6) {
      GlaukaColumnWave(levels: store.levels)
      if store.thumb != nil, !store.look.shotDropped {
        GlaukaSmallThumb(image: store.thumb)
        Button(action: actions.dropShot) {
          Text(verbatim: "×").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
        }
        .buttonStyle(.plain).help("Drop the shot").accessibilityLabel("Drop the shot")
      }
      Text(verbatim: w.text).font(WidgetUI.mono(12)).foregroundStyle(w.live ? WidgetUI.tx : WidgetUI.dim)
        .lineLimit(2)
      Spacer(minLength: 0)
    }
  }

  @ViewBuilder private var sentWords: some View {
    let words = store.heard.trimmingCharacters(in: .whitespacesAndNewlines)
    if !words.isEmpty || store.thumb != nil {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: "›").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
          .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
        if store.thumb != nil, !store.look.shotDropped {
          GlaukaSmallThumb(image: store.thumb).padding(.trailing, 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
        }
        Text(verbatim: words).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func run(_ k: GlaukaSurface.Key) {
    switch (k.key, k.word) {
    case ("↵", "send text only"): actions.secret(.textOnly)
    case ("", "send anyway"): actions.secret(.anyway)
    case ("↵", _): actions.submitLook()
    case (_, "again sends"): actions.submitLook()
    default: actions.escape()
    }
  }
}

// MARK: - W10 i W11: odpowiedź Glauki, cofnięcie, szkice z planu

/// Odpowiedź planu Glauki na lewej powierzchni (zamiast dymka pod widgetem): Twoja prośba, wiersz odpowiedzi, druga
/// linia, wysłane szkice z godziną, wiersz pytania do Glauki, szkice (wybrany rozwinięty, reszta po wierszu) albo
/// start nowego agenta; `⌘Z undo` przez okno cofnięcia. `↵` wysyła tylko wybrany szkic.
struct GlaukaReplySurface: View {
  let state: BubbleState
  var now: Double
  var width: CGFloat = GlaukaSurface.maxWidth
  /// Adresat po `agentId`: słowo stanu, czy pracuje (wtedy `send after its turn`), Mac; nil = `idle` na tym Macu.
  var statusOf: (String) -> GlaukaDraftList.Addressee? = { _ in nil }
  /// Stan początkowy fokusu i wyboru (uprząż kadrów); w aplikacji zmienia je klawiatura.
  var initialAskFocus = false
  var initialAsk = ""
  var initialSelect = 0
  var onUndo: () -> Void = {}
  /// `↵` przy szkicu: `agentId` wybranego szkicu (nil przy starcie agenta).
  var onConfirm: (String?) -> Void = { _ in }
  var onCancel: () -> Void = {}
  var onPark: () -> Void = {}
  var onOpen: () -> Void = {}
  /// `↵ tell Glauka` z wiersza pytania: tekst poprawki i nazwa wybranego szkicu.
  var onTell: (String, String?) -> Void = { _, _ in }
  var onCopy: (String) -> Void = { _ in }
  var onSpeak: () -> Void = {}
  /// `↵ Install Claude Code` przy stanie „Needs Claude” (Set Up › Connect your agents).
  var onInstall: () -> Void = {}
  /// Wiersz adresata: Glauka mówi, głos wyciszony, przełącznik głosu.
  var speaking = false
  var muted = false
  var onMute: () -> Void = {}
  /// Szkic do agenta na innym Twoim Macu (tylko przy włączonym Multiplayerze) i linie po jego `↵`. Niezależny od
  /// szkiców Glauki: stoi na tej samej liście, ale wysyła go `OwnDesk`.
  var own: OwnDraft?
  var ownLines: [OwnLine] = []
  var ownActions = OwnDraftActions()
  @State private var list = GlaukaDraftList()
  @State private var askFocus = false
  @State private var ask = ""
  @FocusState private var askField: Bool
  /// Fokus ma lista po prawej: po lewej nic nie ma kursora (fokus jednej powierzchni naraz).
  @Environment(\.surfaceFocusElsewhere) private var elsewhere

  var body: some View {
    VStack(alignment: .leading, spacing: SurfaceTokens.partGap) {
      // Odłożony szkic to jeden wiersz, bez wiersza adresata.
      if !(state.parked && state.card != nil) {
        GlaukaAddresseeRow(name: "Glauka",
                           state: GlaukaSurface.addresseeState(phase: state.thinking ? .thinking : .closed, speaking: speaking),
                           muted: muted, speaking: speaking, onMute: onMute, onClose: onCancel)
      }
      if state.parked, let card = state.card {
        parkedRow(card)
      } else {
        // Najwyżej 320 pt: rozmowa i szkice przewijają się, linia klawiszy stoi.
        SurfaceScroll(cap: GlaukaSurface.scrollCap) {
          VStack(alignment: .leading, spacing: 0) {
            conversation
            if let card = state.card {
              drafts(card).padding(.top, SurfaceTokens.partGap)
            } else if let o = own {
              GlaukaOwnDraftRows(draft: o, width: width, focused: cursor.own, actions: ownActions).padding(.top, SurfaceTokens.partGap)
            }
          }
        }
      }
      GlaukaKeyLineView(line: keys, width: width, yields: own != nil, run: run).padding(.top, SurfaceTokens.keyLineLift)
    }
    .padding(GlaukaSurfaceStyle.pad)
    .frame(width: width, alignment: .leading)
    .background(GlaukaSurfaceStyle.shape().fill(GlaukaSurfaceStyle.fill))
    .background(shortcuts)
    .onAppear {
      askFocus = initialAskFocus
      ask = initialAsk
      syncList()
      if initialSelect > 0 { list.move(initialSelect) }
      ownActions.focus(ownFocused)
    }
    .onChange(of: state.card) { _, _ in syncList() }
    .onChange(of: own) { _, _ in syncList() }
    // Maska szkicu do innego Maca, który wraca do fokusu (`↑↓`, `⇥`), jest pokazana na nowo.
    .onChange(of: ownFocused) { _, f in ownActions.focus(f) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Glauka")
  }

  private var keys: GlaukaKeyLine {
    GlaukaReplyRows.keys(state: state, now: now, list: list, askFocus: askFocus && hasDrafts, own: own)
  }

  /// Szkic albo start agenta: jest wiersz pytania do Glauki i `⇥`.
  private var hasDrafts: Bool { state.card?.phase == .ready || own != nil }

  /// Klawiatura należy do szkicu do agenta na innym Macu (reguła: `GlaukaReplyRows.ownFocused`). Model dostaje ten
  /// fokus osobno od fokusu listy po prawej i sam liczy z nich fokus szkicu.
  private var ownFocused: Bool { GlaukaReplyRows.ownFocused(state: state, list: list, own: own, askFocus: askFocus) }

  /// Elementy z kursorem; przy fokusie listy po prawej żaden (`GlaukaReplyRows.cursor`).
  private var cursor: GlaukaLeftCursor {
    GlaukaReplyRows.cursor(state: state, list: list, own: own, askFocus: askFocus, elsewhere: elsewhere)
  }

  @ViewBuilder private var conversation: some View {
    if let a = state.asked?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty {
      sign("›", a, tone: WidgetUI.tx2, signTone: WidgetUI.dim)
    }
    if state.thinking {
      Text(verbatim: "Thinking…").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
        .padding(.leading, GlaukaSurfaceStyle.column)
    } else if !state.text.isEmpty {
      Text(verbatim: state.text).font(WidgetUI.mono(12))
        .foregroundStyle(state.tone == .error ? WidgetUI.cu : WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true).padding(.leading, GlaukaSurfaceStyle.column)
    }
    if let n = state.note {
      Text(verbatim: n).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2)
        .fixedSize(horizontal: false, vertical: true).padding(.leading, GlaukaSurfaceStyle.column)
    }
    ForEach(Array(state.sent.enumerated()), id: \.offset) { _, d in sentRow(d) }
    ForEach(ownLines, id: \.id) { GlaukaOwnLineRow(line: $0) }
    if hasDrafts { askRow } else if !state.thinking { questionRow }
  }

  /// Bez szkicu: wiersz pytania `› Ask Glauka` z kursorem; `↵ ask` wysyła pytanie do Glauki. Bez Claude Code pole
  /// jest nieaktywne i mówi „needs Claude”.
  @ViewBuilder private var questionRow: some View {
    if state.needsClaude {
      sign("›", NeedsClaude.label, tone: WidgetUI.dim, signTone: WidgetUI.dim)
        .padding(.top, SurfaceTokens.partGap)
        .accessibilityLabel("Ask Glauka, \(NeedsClaude.label)")
    } else {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: "›").font(WidgetUI.mono(12, .semibold)).foregroundStyle(cursor.ask ? WidgetUI.cu : WidgetUI.dim)
          .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
        TextField("", text: $ask, prompt: Text(verbatim: "Ask Glauka").foregroundColor(WidgetUI.dim))
          .textFieldStyle(.plain).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx)
          .focused($askField).onSubmit { tell() }
          .accessibilityLabel("Ask Glauka")
      }
      .padding(.top, SurfaceTokens.partGap)
      .onAppear { askField = true }
    }
  }

  /// Wiersz ze znakiem w kolumnie 14 pt.
  private func sign(_ mark: String, _ text: String, tone: Color, signTone: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: mark).font(WidgetUI.mono(12)).foregroundStyle(signTone)
        .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
      Text(verbatim: text).font(WidgetUI.mono(12)).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// `✓ Landing sent · 14:02`: nazwa 600, reszta w `tx2`, bez koloru potwierdzenia.
  private func sentRow(_ d: SentDraft) -> some View {
    let line = GlaukaDraftList.sentLine(name: d.name, at: d.at)
    let tail = String(line.dropFirst(d.name.count))
    return HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "✓").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2)
        .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
      (Text(verbatim: d.name).fontWeight(.semibold).foregroundColor(WidgetUI.tx)
        + Text(verbatim: tail).foregroundColor(WidgetUI.tx2)).font(WidgetUI.mono(12))
    }
  }

  /// Wiersz pytania do Glauki: podpowiedź w `dim`, po `⇥` pole z kursorem i miedzianym znakiem.
  @ViewBuilder private var askRow: some View {
    if askFocus {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(verbatim: "›").font(WidgetUI.mono(12, .semibold)).foregroundStyle(cursor.ask ? WidgetUI.cu : WidgetUI.dim)
          .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
        TextField("", text: $ask, prompt: Text(verbatim: "Tell Glauka what to change").foregroundColor(WidgetUI.dim))
          .textFieldStyle(.plain).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx)
          .focused($askField).onSubmit { tell() }
      }
    } else {
      Button { focusAsk(true) } label: {
        sign("›", "Tell Glauka what to change", tone: WidgetUI.dim, signTone: WidgetUI.dim).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  private func syncList() {
    if let c = state.card {
      let keep = list.current?.id
      list = GlaukaDraftList.from(c, status: statusOf).adding(own: own)
      if let k = keep { list.select(id: k) }
    } else {
      list = GlaukaDraftList().adding(own: own)
    }
  }

  @ViewBuilder private func drafts(_ card: ConfirmCard) -> some View {
    if case let .start(s, phase) = card {
      let h = GlaukaReplyRows.startHeader(s)
      addressee(Text(verbatim: h.title).fontWeight(.semibold).foregroundColor(WidgetUI.tx),
                right: phase == .working ? "starting…" : h.provider, dot: false, busy: false)
      prompt(s.prompt, cursor: false)
      // Obok startu agenta szkic do innego Maca stoi jak niewybrany szkic z listy: zwinięty wiersz; `↓` albo klik
      // go wybiera i dopiero wtedy jest rozwinięty, z kursorem i własną linią klawiszy.
      if let o = own {
        if list.ownSelected {
          GlaukaOwnDraftRows(draft: o, width: width, focused: cursor.own, actions: ownActions).padding(.top, SurfaceTokens.partGap)
        } else {
          Button { list.select(id: GlaukaDraftList.ownId) } label: { collapsed(GlaukaDraftList.ownItem(o)) }
            .buttonStyle(.plain).padding(.top, SurfaceTokens.partGap)
        }
      }
    } else {
      ForEach(Array(list.items.enumerated()), id: \.offset) { i, item in
        if i == list.selected, item.id == GlaukaDraftList.ownId, let o = own {
          GlaukaOwnDraftRows(draft: o, width: width, focused: cursor.own, actions: ownActions)
        } else if i == list.selected {
          addressee(nameText(item), right: item.status, dot: true, busy: item.busy)
          prompt(item.prompt, cursor: cursor.draft)
        } else if item.sentAt == nil {
          Button { list.select(id: item.id) } label: { collapsed(item) }.buttonStyle(.plain)
        }
      }
    }
  }

  /// Odłożony szkic: nazwa, początek promptu, `draft kept`; `↵ open` i `discard` w linii klawiszy.
  private func parkedRow(_ card: ConfirmCard) -> some View {
    let name: String
    let text: String
    switch card {
    case let .start(s, _): name = GlaukaReplyRows.startHeader(s).title; text = s.prompt
    case .send:
      let item = GlaukaReplyRows.parkedItem(list)
      name = item?.name ?? "draft"; text = item?.prompt ?? ""
    }
    return HStack(spacing: 4) {
      Text(verbatim: name).font(WidgetUI.mono(12, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1).fixedSize()
      SurfaceChevron()
      Text(verbatim: text).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        .truncationMode(.tail).padding(.leading, 6)
      Spacer(minLength: 8)
      Text(verbatim: "draft kept").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1).fixedSize()
    }
    .frame(height: SurfaceTokens.rowHeight)
  }

  private func dot(_ busy: Bool) -> some View {
    SurfaceDot(color: busy ? SurfaceUI.working : SurfaceUI.value)
  }

  /// Nazwa szkicu: `mini › Deploy` jak w wierszu adresata szkicu do innego Maca (nazwy 600, `›` w `muted` 400),
  /// bez Maca sama nazwa 600. Ta sama forma w wierszu wybranym i zwiniętym.
  private func nameText(_ item: GlaukaDraftList.Item) -> Text {
    let name = Text(verbatim: item.name).fontWeight(.semibold).foregroundColor(WidgetUI.tx)
    guard let mac = item.mac else { return name }
    return Text(verbatim: mac).fontWeight(.semibold).foregroundColor(WidgetUI.tx)
      + Text(verbatim: " › ").foregroundColor(SurfaceUI.muted) + name
  }

  private func addressee(_ name: Text, right: String, dot showDot: Bool, busy: Bool) -> some View {
    HStack(spacing: 4) {
      name.font(WidgetUI.mono(12)).lineLimit(1)
      SurfaceChevron()
      Spacer(minLength: 8)
      if showDot { dot(busy) }
      Text(verbatim: right).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1).fixedSize()
    }
    .frame(height: SurfaceTokens.rowHeight)
  }

  private func collapsed(_ item: GlaukaDraftList.Item) -> some View {
    HStack(spacing: 4) {
      nameText(item).font(WidgetUI.mono(12)).lineLimit(1).fixedSize()
      SurfaceChevron()
      Text(verbatim: item.prompt).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim).lineLimit(1)
        .truncationMode(.tail).padding(.leading, 6)
      Spacer(minLength: 8)
      dot(item.busy)
      Text(verbatim: item.status).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).lineLimit(1).fixedSize()
    }
    .frame(height: SurfaceTokens.rowHeight)
    .contentShape(Rectangle())
  }

  private func prompt(_ text: String, cursor: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "›").font(WidgetUI.mono(12, .semibold)).foregroundStyle(cursor ? WidgetUI.cu : WidgetUI.dim)
        .frame(width: GlaukaSurfaceStyle.column, alignment: .leading)
      Text(verbatim: text).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func focusAsk(_ on: Bool) {
    askFocus = on
    askField = on
  }

  private func tell() {
    let t = ask.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    onTell(t, list.current?.name)
    ask = ""
    focusAsk(false)
  }

  private func confirm() {
    if case .send? = state.card { onConfirm(list.current?.id) } else { onConfirm(nil) }
  }

  /// Pozycja linii klawiszy i skróty idą jedną trasą (`GlaukaReplyRows.route`, testy w MOCore).
  private func run(_ k: GlaukaSurface.Key) {
    let isRepeat = KeyGesture.isRepeat
    switch GlaukaReplyRows.route(k, state: state, list: list, own: own, askFocus: askFocus, isRepeat: isRepeat) {
    case let .own(a): perform(a, isRepeat: isRepeat)
    case let .glauka(a): perform(a)
    case .none: break
    }
  }

  private func perform(_ a: GlaukaReplyRoute.Own, isRepeat: Bool) {
    switch a {
    case .enter: ownActions.enter(isRepeat)
    case .sendAsShown: ownActions.sendAsShown(isRepeat)
    case .copy: ownActions.copy()
    case .speak: ownActions.speak()
    case .glauka: ownActions.glauka()
    case .escape: ownActions.escape(isRepeat)
    }
  }

  private func perform(_ a: GlaukaReplyRoute.Glauka) {
    switch a {
    case .undo: onUndo()
    case .install: onInstall()
    case .open: onOpen()
    case .tell: tell()
    case .confirm: confirm()
    case .cancel: onCancel()
    case .toggleAsk: focusAsk(!askFocus)
    case .cycle: move(1)
    case .copy: onCopy(list.current?.prompt ?? state.card?.preview ?? "")
    case .speak: onSpeak()
    case .leaveAsk: focusAsk(false)
    case .park: onPark()
    }
  }

  private func move(_ by: Int) { list = GlaukaReplyRows.moved(list, by: by, state: state) }

  /// Skrót spoza trasy klawiszy działa raz, jak w panelu (`MPKeyRoute`): powtórzenie przytrzymanego klawisza nic nie
  /// robi. Strzałki przesuwają wybór także z powtórzenia.
  private func once(_ f: () -> Void) { if !KeyGesture.isRepeat { f() } }

  private var shortcuts: some View {
    ZStack {
      Button("") { once(onUndo) }.keyboardShortcut("z", modifiers: .command).disabled(state.undo == nil)
      Button("") { run(.init("⌘↵", "send as shown")) }.keyboardShortcut(.return, modifiers: .command)
        .disabled(!GlaukaReplyRows.sendAsShownEnabled(state: state, list: list, own: own, askFocus: askFocus))
      Button("") { run(.init("esc", "")) }.keyboardShortcut(.cancelAction)
      Button("") { once(onCancel) }.keyboardShortcut(.delete, modifiers: .command).disabled(!state.parked)
      Button("") { once { focusAsk(!askFocus) } }.keyboardShortcut(.tab, modifiers: []).disabled(!hasDrafts || state.parked)
      Button("") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
      Button("") { move(1) }.keyboardShortcut(.downArrow, modifiers: [])
    }
    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }
}
