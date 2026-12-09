// Karta agenta (`Glauka › <agent>`) na lewej powierzchni Glauki, w miejscu rozmowy: temat, metryczka, `goal`, `done`,
// `now`, `asks`, wiersz czasu i jedna linia klawiszy (`⌘R` po prawej). Jedna kolumna 360 pt, JetBrains Mono 12/17
// (każdy wiersz, także zawinięty, równo 17 pt: `surfaceLeading()`), wartości z `SurfaceTokens`, bez ramek w środku.
// Logika i teksty: `MOCore/Widget/AgentCardSurface.swift`.
//
// Treść karty pochodzi z transkryptu agenta: każdy tekst idzie przez `Text(verbatim:)` (bez Markdownu, odnośników i
// wykrywania adresów), a karta nie ma klawisza, który pisze do agenta. `↵` otwiera prawdziwy terminal albo prawdziwe
// pytanie z hooka; `⌘R` prosi usługę o czytanie na żądanie; `esc` wraca do rozmowy albo zamyka powierzchnię.
import AppKit
import MOCore
import SwiftUI

/// Otwarta karta: który agent, skąd weszła i co usługa o nim wie. Używana tylko z wątku głównego.
final class AgentCardStore: ObservableObject, @unchecked Sendable {
  static let shared = AgentCardStore()

  struct Target: Equatable {
    var agentId: String
    var name: String
    var state: WidgetRowState
    var project: String
    /// Z rozmowy (`esc back`) albo z menu wiersza (samo `esc`).
    var fromConversation: Bool
  }

  @Published private(set) var target: Target?
  @Published private(set) var card: AgentCardData?
  @Published private(set) var failure: String?
  @Published private(set) var nowMs: Double = Date().timeIntervalSince1970 * 1000

  var client = AgentCardClient(poster: LocalDaemonPoster(port: AppConfig.paths.port))
  /// Panel postaci bierze klawiaturę (esc, ⌘R, ↵).
  var onFocus: (() -> Void)?
  /// `↵ terminal` i `↵ answer`: te same drogi co klik w wiersz agenta.
  var terminal: ((String) -> Void)?
  var answer: ((String) -> Void)?
  /// Bieżący stan wiersza agenta (kropka i słowo w tytule); nil = wiersz zniknął.
  var stateOf: ((String) -> WidgetRowState?)?
  private var timer: Timer?
  private var loading = false

  var isOpen: Bool { target != nil }

  func show(_ t: Target) {
    target = t
    card = nil
    failure = nil
    tick()
    WidgetR3Bridge.shared.showGlauka?()
    onFocus?()
    timer?.invalidate()
    let tm = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(tm, forMode: .common)
    timer = tm
  }

  /// Uprząż kadrów: karta bez usługi, zegara i sieci.
  func preview(_ t: Target, card: AgentCardData?, failure: String? = nil, nowMs: Double) {
    target = t
    self.card = card
    self.failure = failure
    self.nowMs = nowMs
  }

  func close() {
    timer?.invalidate()
    timer = nil
    target = nil
    card = nil
    failure = nil
  }

  /// Gest z linii klawiszy albo skrótu. Powtórzenie przytrzymanego klawisza nie czyta i nie otwiera drugi raz.
  func run(_ key: String) {
    guard let t = target else { return }
    switch AgentCardSurface.route(key, state: card?.state, waiting: t.state.waits, isRepeat: KeyGesture.isRepeat) {
    case .terminal: terminal?(t.agentId)
    case .answer: answer?(t.agentId)
    case .read: read()
    case .back: close()
    case .none: break
    }
  }

  private func read() {
    guard let t = target else { return }
    client.refresh(id: t.agentId) { [weak self] r in DispatchQueue.main.async { self?.apply(r, for: t.agentId) } }
  }

  /// Co 2 s: stan wiersza i karta z usługi (tylko odczyt, bez modelu).
  private func tick() {
    nowMs = Date().timeIntervalSince1970 * 1000
    guard let t = target else { return }
    if let s = stateOf?(t.agentId), s != t.state { target?.state = s }
    guard !loading else { return }
    loading = true
    client.get(id: t.agentId) { [weak self] r in DispatchQueue.main.async { self?.loading = false; self?.apply(r, for: t.agentId) } }
  }

  private func apply(_ r: Result<AgentCardData, GlaukaDeskFailure>, for id: String) {
    guard target?.agentId == id else { return }
    switch r {
    case let .success(c): card = c; failure = nil
    case let .failure(f): if card == nil { failure = f == .oldService ? GlaukaDeskText.oldService : f.sentence }
    }
  }
}

struct AgentCardSurfaceView: View {
  @ObservedObject var store: AgentCardStore
  var width: CGFloat = SurfaceTokens.width

  var body: some View {
    if let t = store.target {
      content(t)
    }
  }

  private func content(_ t: AgentCardStore.Target) -> some View {
    let c = store.card
    let keys = AgentCardSurface.keys(c?.state, waiting: t.state.waits, fromConversation: t.fromConversation)
    return VStack(alignment: .leading, spacing: 0) {
      title(t)
      AgentCardScroll(cap: scrollCap) {
        VStack(alignment: .leading, spacing: 0) {
          if let c { cardBody(c, t) } else { pending(t) }
        }
      }
      .padding(.top, SurfaceTokens.titleGap)
      if let c { timeRow(c, t).padding(.top, SurfaceTokens.partGap) }
      GlaukaKeyLineView(line: keys, width: width) { store.run($0.key) }.padding(.top, SurfaceTokens.keyLineTop)
    }
    .padding(SurfaceUI.insets)
    .frame(width: width, alignment: .leading)
    .frame(maxHeight: SurfaceTokens.maxHeight, alignment: .top)
    .background(SurfaceUI.shape().fill(SurfaceUI.fill))
    .background(shortcuts)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("What Glauka knows about \(t.name)")
  }

  /// Środek przewija się pod tytułem; tytuł, wiersz czasu i linia klawiszy stoją.
  private var scrollCap: CGFloat {
    SurfaceTokens.maxHeight - SurfaceTokens.padTop - SurfaceTokens.padBottom - SurfaceTokens.rowHeight - SurfaceTokens.titleGap
      - SurfaceTokens.partGap - SurfaceTokens.bodyLeading - SurfaceTokens.keyLineTop - SurfaceTokens.keyLineHeight
  }

  // MARK: tytuł

  /// `Glauka › Landing`, po prawej kropka i słowo stanu agenta, potem `×`. Klik w `Glauka` = `esc back`.
  private func title(_ t: AgentCardStore.Target) -> some View {
    let st = AgentCardSurface.agentState(t.state)
    let room = SurfaceYield.bodyChars(width: width) - st.word.count - 6
    let names = SurfaceYield.names(mac: "Glauka", agent: t.name, room: room)
    return SurfaceTitleRow {
      HStack(spacing: 0) {
        Button { store.run("esc") } label: { SurfaceName(text: names.mac) }.buttonStyle(.plain).help("Back")
        Text(verbatim: " › ").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        SurfaceName(text: names.agent)
      }
    } trailing: {
      HStack(spacing: SurfaceTokens.dotToName) {
        SurfaceDot(color: SurfaceUI.dot(st.dot))
        Text(verbatim: st.word).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
        Button { store.close() } label: {
          Text(verbatim: "×").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Close").accessibilityLabel("Close")
      }
    }
  }

  // MARK: treść

  @ViewBuilder private func pending(_ t: AgentCardStore.Target) -> some View {
    Text(verbatim: AgentCardSurface.meta(nil, project: t.project)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(1)
      .surfaceLeading()
      .padding(.leading, SurfaceTokens.rowEdge)
    SurfaceSignRow(sign: "·", text: store.failure ?? "Asking the background service…", tone: SurfaceUI.value, signTone: SurfaceUI.value)
      .surfaceLeading()
      .padding(.top, SurfaceTokens.partGap)
  }

  /// Treść karty stoi w jednej kolumnie 28 pt od krawędzi czerni (`rowEdge` od wcięcia): temat, metryczka, etykiety
  /// wierszy, tabela faktów i tekst wiersza czasu. Znaki (`–`, `·`, kropka, `?`) stoją w kolumnie znaku przed nią.
  @ViewBuilder private func cardBody(_ c: AgentCardData, _ t: AgentCardStore.Target) -> some View {
    if let line = AgentCardSurface.factsLine(c) {
      SurfaceSignRow(sign: "–", text: line, tone: SurfaceUI.value, signTone: SurfaceUI.value).surfaceLeading()
    }
    if !c.factsOnly, !c.topic.isEmpty, c.state != .empty, c.state != .codex, c.state != .needsClaude {
      Text(verbatim: c.topic).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text)
        .lineLimit(2).surfaceLeading().fixedSize(horizontal: false, vertical: true)
        .padding(.leading, SurfaceTokens.rowEdge)
    }
    if !c.factsOnly {
      Text(verbatim: AgentCardSurface.meta(c, project: t.project)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        .lineLimit(1).truncationMode(.tail).surfaceLeading()
        .padding(.leading, SurfaceTokens.rowEdge)
    }
    let rows = AgentCardSurface.rows(c)
    if !rows.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, r in cardRow(r) }
      }
      .padding(.top, SurfaceTokens.partGap)
    }
    if c.factsOnly {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(AgentCardSurface.facts(c, agent: t.name).enumerated()), id: \.offset) { _, f in
          HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: f.label).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
              .frame(width: SurfaceTokens.labelCol, alignment: .leading)
            Text(verbatim: f.value).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1).truncationMode(.tail)
          }
          .surfaceLeading()
        }
      }
      .padding(.leading, SurfaceTokens.rowEdge)
      .padding(.top, SurfaceTokens.partGap)
    }
  }

  /// Etykieta w kolumnie 36 pt (28 pt od krawędzi czerni), treść zawija się; `done` z `✓` w kolumnie 14 pt.
  private func cardRow(_ r: AgentCardSurface.Row) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: r.label).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted)
        .frame(width: SurfaceTokens.labelColShort, alignment: .leading)
      if r.items.isEmpty {
        Text(verbatim: r.text).font(SurfaceUI.body()).foregroundStyle(color(r.tone))
          .surfaceLeading().fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(r.items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 0) {
              Text(verbatim: "✓").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
                .frame(width: SurfaceTokens.signColumn, alignment: .leading)
              Text(verbatim: item).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
                .surfaceLeading().fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
    .padding(.leading, SurfaceTokens.rowEdge)
  }

  private func color(_ t: AgentCardSurface.Row.Tone) -> Color {
    switch t {
    case .text: return SurfaceUI.text
    case .value: return SurfaceUI.value
    case .muted: return SurfaceUI.muted
    }
  }

  // MARK: wiersz czasu

  private func timeRow(_ c: AgentCardData, _ t: AgentCardStore.Target) -> some View {
    let l = AgentCardSurface.timeLine(c, agent: t.name, agentDone: t.state == .done, nowMs: store.nowMs)
    let tone: Color = l.tone == .muted ? SurfaceUI.muted : l.tone == .value ? SurfaceUI.value : SurfaceUI.text
    return HStack(alignment: .firstTextBaseline, spacing: 0) {
      Group {
        switch l.sign {
        case .blank: Color.clear.frame(width: SurfaceTokens.signColumn, height: 0)
        case .dot: SurfaceDot(color: SurfaceUI.working)
        case .middot: Text(verbatim: "·").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        case .question: Text(verbatim: "?").font(SurfaceUI.body(.bold)).foregroundStyle(SurfaceUI.waiting)
        }
      }
      // Kolumna znaku zawsze ta sama, także bez znaku: tekst wiersza czasu nie skacze między stanami.
      .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      Text(verbatim: l.text).font(SurfaceUI.body()).foregroundStyle(tone)
        .surfaceLeading().fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: skróty

  private var shortcuts: some View {
    ZStack {
      Button("") { store.run("esc") }.keyboardShortcut(.cancelAction)
      Button("") { store.run("⌘R") }.keyboardShortcut("r", modifiers: .command)
      Button("") { store.run("↵") }.keyboardShortcut(.return, modifiers: [])
    }
    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
  }
}

/// Środek karty: wysokość z treści, najwyżej `cap`; przy nadmiarze widać początek karty (temat), a dół zanika na
/// 16 pt. Bez przewijania na dół, które ma rozmowa.
private struct AgentCardScroll<Content: View>: View {
  let cap: CGFloat
  @ViewBuilder var content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView(.vertical, showsIndicators: height > cap) {
      VStack(alignment: .leading, spacing: 0) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { g in Color.clear.preference(key: AgentCardScrollHeight.self, value: g.size.height) })
    }
    .frame(height: min(max(height, 1), cap))
    .mask(
      VStack(spacing: 0) {
        Color.black
        if height > cap { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: SurfaceTokens.fadeHeight) }
      }
    )
    .onPreferenceChange(AgentCardScrollHeight.self) { height = $0 }
  }
}

private struct AgentCardScrollHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
