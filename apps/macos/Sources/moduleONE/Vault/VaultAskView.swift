// Sejf: karta pytania o sekret pod wcięciem w języku karty agenta (kadr B7): czarna powierzchnia 360 pt bez obrysu,
// JetBrains Mono 12/17, wiersz tytułu (kto prosi · „asks for a secret” bursztynem, zawijane, nigdy ucięte · licznik), linia
// zaufania w całości — nazwy sekretów, kto (rodzaj agenta i pid z jądra), katalog, polecenie, zakres i czas — nic nie
// jest ucięte, bo zgoda pada przy tym tekście. Zdanie agenta jest niezaufane: przygaszone, w cudzysłowie, do dwóch
// wierszy. Ostrzeżenia bursztynem ze znakiem `!`. Na dole dwa przyciski 28 pt w rzędzie: „Allow <czas>” jasny,
// „Deny” ciemny bez koloru. Karta przyjmuje tylko mysz (bez linii klawiszy i bez skrótów); przyciski i wybór zakresu
// lub czasu są przygaszone do końca uzbrojenia 450 ms. Bez pasków akcentu z lewej, bez ramek w środku.
import MOCore
import SwiftUI

struct VaultAskView: View {
  static let width: CGFloat = SurfaceTokens.width
  /// Kolumna etykiet linii zaufania (`from`, `in`, `runs`, `scope`, `for`): krótka kolumna i odstęp słów.
  static let labelColumn: CGFloat = SurfaceTokens.labelColShort + SurfaceTokens.wordGap

  enum Action: Equatable { case allow(Int), deny, scope(VaultScope), pick(Int), revoke }

  let state: VaultAskState
  let act: (Action) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let a = state.allowed {
        SurfaceTitleRow {
          Text(verbatim: "✓").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
            .frame(width: SurfaceTokens.signColumn, alignment: .leading)
          Text(verbatim: VaultCopy.allowed(a, clock: Self.clock).lowercased()).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
            .lineLimit(1)
        } trailing: {
          Button { act(.revoke) } label: {
            Text(verbatim: VaultCopy.revoke.lowercased()).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).focusable(false)
        }
      } else if let r = state.request {
        card(r)
      }
    }
    .surfaceChrome(width: Self.width)
    .font(SurfaceUI.body())
  }

  var counter: String? { state.total > 1 ? VaultCopy.counter(state.index, of: state.total) : nil }
  /// „Allow” tylko na to, co widać (`VaultAskTitle.allowVisible`).
  var titleFits: Bool {
    state.request.map { VaultAskTitle.allowVisible($0, card: Self.width, counter: counter, measure: SurfaceUI.textWidth) } ?? false
  }

  @ViewBuilder func card(_ r: VaultRequest) -> some View {
    // Kto prosi i o co: w całości, zawijane po słowach (nigdy ucięte); licznik z prawej nie zabiera słów.
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      (Text(verbatim: VaultCopy.who(r.subject)).font(SurfaceUI.body(.semibold)).foregroundColor(SurfaceUI.text)
        + Text(verbatim: " " + VaultAskTitle.verb(r)).foregroundColor(SurfaceUI.waiting))
        .font(SurfaceUI.body()).surfaceLeading().fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: SurfaceTokens.dotToName)
      if let counter { Text(verbatim: counter).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).fixedSize() }
    }
    .frame(minHeight: SurfaceTokens.rowHeight)
    // Nazwy sekretów: pełne, krojem nazwy, łamane (także w środku długiej nazwy), nigdy ucięte.
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: "?").font(SurfaceUI.body(.bold)).foregroundStyle(SurfaceUI.waiting)
        .frame(width: SurfaceTokens.signColumn, alignment: .leading)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(r.names, id: \.self) { n in
          Text(verbatim: n).font(SurfaceUI.body(.semibold)).foregroundStyle(SurfaceUI.text).surfaceLeading()
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.top, SurfaceTokens.titleGap)
    fact("from", "pid \(r.subject.pid)")
    // Pełna ścieżka (tylda zamiast katalogu domowego), bez skracania środka: przy niej pada zgoda.
    if let cwd = r.subject.cwd { fact("in", (cwd as NSString).abbreviatingWithTildeInPath) }
    if let cmd = r.cmd { fact("runs", cmd) }
    if let reason = r.reason {
      fact("says", "“\(reason)”", tone: SurfaceUI.muted, limit: 2)
    }
    scopeRow(r)
    if !r.reveal { durationRow() }
    if !r.reveal, let longest = state.durations.max(), longest < VaultLimits.durations.max()! {
      fact("", VaultCopy.capLine(longest), tone: SurfaceUI.muted)
    }
    if r.subject.kind == .human || r.reveal || r.burst > 0 || state.error != nil {
      Color.clear.frame(height: SurfaceTokens.partGap)
    }
    if r.subject.kind == .human { warn(VaultCopy.humanCheck) }
    if r.reveal { warn(VaultCopy.warnPrint) }
    if r.burst > 0 { warn(VaultCopy.warnBurst) }
    if let e = state.error { warn(e, tone: SurfaceUI.failed) }
    HStack(spacing: SurfaceTokens.buttonGap) {
      DecisionButton(title: r.reveal ? VaultCopy.allowOnce : "Allow " + VaultCopy.duration(state.ttl), key: nil, filled: true) {
        act(.allow(r.reveal ? VaultLimits.revealTtl : state.ttl))
      }
      .disabled(!titleFits).opacity(titleFits ? 1 : 0.45)
      DecisionButton(title: VaultCopy.deny, key: nil, filled: false) { act(.deny) }
    }
    .disabled(!state.armed)
    .opacity(state.armed ? 1 : 0.45)
    .padding(.top, SurfaceTokens.keyLineTop)
  }

  /// Wiersz linii zaufania: etykieta w krótkiej kolumnie, treść w całości (łamana), chyba że `limit`.
  func fact(_ label: String, _ text: String, tone: Color = SurfaceUI.text, limit: Int? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
        .frame(width: Self.labelColumn, alignment: .leading)
      Text(verbatim: text).foregroundStyle(tone).surfaceLeading()
        .lineLimit(limit).truncationMode(.tail)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.leading, SurfaceTokens.signColumn)
  }

  /// Zakres zgody nazwany wprost. Gdy wolno zgodzić się dla projektu: dwa słowa do kliknięcia (wybrane jasne).
  @ViewBuilder func scopeRow(_ r: VaultRequest) -> some View {
    if VaultLimits.projectScopeEnabled && !r.reveal && r.subject.kind == .agent && r.subject.cwd != nil {
      choiceRow("scope", [(VaultCopy.scopeAgent, state.scope == .agent, Action.scope(.agent)),
                          (VaultCopy.scopeProject, state.scope == .project, Action.scope(.project))])
    } else {
      fact("scope", VaultCopy.scopeAgent)
    }
  }

  /// Czas zgody: dozwolone czasy do kliknięcia, wybrany jasny 600; przycisk „Allow” niesie wybrany czas.
  func durationRow() -> some View {
    choiceRow("for", state.durations.map { (VaultCopy.duration($0), $0 == state.ttl, Action.pick($0)) })
  }

  func choiceRow(_ label: String, _ items: [(String, Bool, Action)]) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: label).foregroundStyle(SurfaceUI.muted)
        .frame(width: Self.labelColumn, alignment: .leading)
      VaultChoiceFlow(spacing: SurfaceTokens.wordGap) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, it in
          Button { act(it.2) } label: {
            Text(verbatim: it.0).font(SurfaceUI.body(it.1 ? .semibold : .regular))
              .foregroundStyle(it.1 ? SurfaceUI.text : SurfaceUI.muted)
              .frame(height: SurfaceTokens.bodyLeading)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).focusable(false)
          .accessibilityAddTraits(it.1 ? .isSelected : [])
        }
      }
    }
    .padding(.leading, SurfaceTokens.signColumn)
  }

  func warn(_ s: String, tone: Color = SurfaceUI.waiting) -> some View {
    SurfaceSignRow(sign: "!", text: s, tone: tone, signTone: tone, signWeight: .bold)
  }

  static func clock(_ t: Int64) -> String {
    let f = DateFormatter(); f.dateFormat = "HH:mm"
    return f.string(from: Date(timeIntervalSince1970: TimeInterval(t)))
  }
}

/// Słowa wyboru w wierszach: łamie do następnego wiersza, gdy się nie mieszczą (zakres „Any agent in this project”).
struct VaultChoiceFlow: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
    for s in subviews {
      let z = s.sizeThatFits(.unspecified)
      if x > 0, x + z.width > width { y += line; x = 0; line = 0 }
      x += z.width + spacing
      line = max(line, z.height)
      widest = max(widest, x - spacing)
    }
    return CGSize(width: min(widest, width), height: y + line)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
    for s in subviews {
      let z = s.sizeThatFits(.unspecified)
      if x > bounds.minX, x + z.width > bounds.maxX { y += line; x = bounds.minX; line = 0 }
      s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(z))
      x += z.width + spacing
      line = max(line, z.height)
    }
  }
}
