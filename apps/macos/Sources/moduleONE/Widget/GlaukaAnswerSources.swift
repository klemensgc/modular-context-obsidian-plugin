// Pod odpowiedzią Glauki (paczka II-4): wiersze-odnośniki do wpisów historii pracy w formie wiersza zakładki Work bez
// projektu (znak wyniku, temat, data, `›`), jedno przygaszone zdanie o źródle oraz karta prośby o odczyt pliku spoza
// projektów i notatek (`? Read ~/…/plan.md?`, pomoc, w linii klawiszy `⌘↵ read once` i klikalne `no`). Odmowy stoją
// jako przygaszony wiersz z powodem. Tekst z usługi rysowany wyłącznie przez `Text(verbatim:)`. Logika: `GlaukaLinks`.
import MOCore
import SwiftUI

struct GlaukaAnswerSources: View {
  let links: [GlaukaLink]
  var source: String?
  var reads: [GlaukaReadAsk] = []
  /// Indeks odnośnika z fokusem (klawiatura z pola pytania); nil = żaden.
  var focus: Int?
  var now: Double = 0
  var open: (GlaukaLink) -> Void = { _ in }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(links.enumerated()), id: \.element.id) { i, l in linkRow(l, focused: focus == i) }
      if let s = source {
        Text(verbatim: s).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true).padding(.leading, SurfaceTokens.signColumn)
      }
      ForEach(reads) { r in
        if r.state == .ask { askRows(r) } else {
          SurfaceSignRow(sign: "–", text: r.refusedLine, tone: SurfaceUI.muted, signTone: SurfaceUI.muted)
            .padding(.top, SurfaceTokens.partGap)
        }
      }
    }
  }

  private func linkRow(_ l: GlaukaLink, focused: Bool) -> some View {
    Button { open(l) } label: {
      HStack(spacing: 0) {
        Text(verbatim: l.sign).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
          .frame(width: SurfaceTokens.signColumn, alignment: .leading)
        Text(verbatim: l.text).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.text).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: SurfaceTokens.dotToName)
        Text(verbatim: l.right(nowMs: now)).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value).lineLimit(1).fixedSize()
        Text(verbatim: " ›").font(SurfaceUI.body()).foregroundStyle(SurfaceUI.muted).fixedSize()
      }
      .frame(height: SurfaceTokens.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: SurfaceTokens.highlightRadius, style: .continuous)
          .fill(focused ? SurfaceUI.highlight : Color.clear)
          .padding(.horizontal, -SurfaceTokens.highlightOutset)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(l.kind == .all ? "Open the whole work history" : "Open this entry in Agent Gallery")
    .accessibilityLabel(l.kind == .all ? "Work history, \(l.count) entries" : "\(l.text), \(l.right(nowMs: now))")
  }

  /// Karta prośby w formie dzisiejszej drugiej zgody: bursztynowy `?` w kolumnie znaku, ścieżka, jedno zdanie pomocy.
  /// Gesty (`⌘↵ read once`, `no`) stoją w linii klawiszy powierzchni.
  private func askRows(_ r: GlaukaReadAsk) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      SurfaceSignRow(sign: "?", text: r.question, tone: SurfaceUI.text, signTone: SurfaceUI.waiting, signWeight: .bold)
      Text(verbatim: r.help).font(SurfaceUI.body()).foregroundStyle(SurfaceUI.value)
        .fixedSize(horizontal: false, vertical: true).padding(.leading, SurfaceTokens.signColumn)
    }
    .padding(.top, SurfaceTokens.partGap)
    .accessibilityElement(children: .combine)
  }
}
