// Linia superagenta kierunku A (WP-MINIMAL-A §4.9): jedna linia 26 pt, pierwsza z trzech, jeden stan naraz —
//   · odliczanie: pusta kropka z niebieską obwódką · „Deck ←” · prompt · „10 s” (mono 12) · Cancel; pasek odliczania
//     2 pt na dolnej krawędzi;
//   · przygotowany prompt: „Deck ←” · prompt · Send · Dismiss;
//   · limit: „Auto” · „Deck used 5/5” · Continue;
//   · spokojny: „Auto” · „Deck, Migration, Docs” · „2/5” · Stop auto.
// Akcje to tekst 13 pt półgruby (`tx`; „Stop auto” w `cu`), bez pigułek i bez wypełnień. Notka (4 s) zastępuje zdanie —
// nigdy w odliczaniu (MOCore jej nie podaje, kontroler wstrzymuje ją do końca), a przy przygotowanym prompcie prefiks
// „Deck ←” ustępuje wtedy „Auto”, żeby notka nie czytała się jak prompt do Decka. Niebieski tylko w obwódce kropki:
// „10 s” i pasek odliczania są w kolorze tekstu (makieta A).
// Trasy wykonuje W2 (`WidgetR3Bridge.superActions`). „Stop auto” i „Show log…” są też w menu prawego kliku linii.
import MOCore
import SwiftUI

private typealias L = WidgetLineLayout

struct SuperagentLineView: View {
  let line: SuperagentLine
  var animate = true
  @ObservedObject private var bridge = WidgetR3Bridge.shared
  @ObservedObject private var clock = SuperagentDaemonClock.shared

  var body: some View {
    ZStack(alignment: .bottom) {
      HStack(spacing: L.gap) {
        LineDot(hue: .dim, hollow: true).frame(width: L.dot)
        content
      }
      .padding(.leading, L.lineLead)
      .padding(.trailing, L.lineTrail)
      .frame(height: L.line)
      if let f = line.state.fireAt, case let .countdown(_, _, _, _, _, _, started) = line.state {
        CountdownBar(fireAt: f, startedAt: started, offsetMs: clock.offsetMs, animate: animate)
          .frame(height: L.countBar)
          .padding(.horizontal, L.lineLead)
      }
    }
    .frame(height: L.line)
    .contentShape(Rectangle())
    .background(GeometryReader { g in
      Color.clear.preference(key: WidgetRowFramesKey.self, value: ["superagent": g.frame(in: .named(WidgetView.space))])
    })
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Auto")
  }

  @ViewBuilder private var content: some View {
    switch line.state {
    case let .countdown(_, name, text, why, decisionId, fireAt, _):
      lead("\(name) ←")
      sentence(text, why: why)
      Spacer(minLength: 0)
      CountdownSeconds(fireAt: fireAt, offsetMs: clock.offsetMs)
      action("Cancel") { bridge.superActions.cancel(decisionId) }
    case let .prepared(_, name, text, why, decisionId):
      if line.note == nil { lead("\(name) ←") } else { label }
      sentence(text, why: why)
      Spacer(minLength: 0)
      action("Send") { bridge.superActions.send(decisionId) }
      action("Dismiss") { bridge.superActions.cancel(decisionId) }
    case let .limit(agentId, name, used, max):
      label
      sentence(SuperagentLineState.limitText(name: name, used: used, max: max), why: "")
      Spacer(minLength: 0)
      action("Continue") { bridge.superActions.extend(agentId) }
        .help("Allow 5 more prompts for the same goal")
    case let .calm(names, counter):
      label
      sentence(names, why: "")
      Spacer(minLength: 0)
      if let c = counter, line.note == nil {
        Text(verbatim: c).font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.dim)
      }
      action("Stop auto", accent: true) { bridge.superActions.stop() }
        .help("Stop auto for every agent now")
    }
  }

  private var label: some View {
    Text("Auto").font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx).fixedSize()
  }

  private func lead(_ s: String) -> some View {
    Text(verbatim: s).font(WidgetUI.sans(13)).foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.tail)
      .layoutPriority(1)
  }

  private func sentence(_ s: String, why: String) -> some View {
    Text(verbatim: line.note ?? s).font(WidgetUI.sans(13))
      .foregroundStyle(line.note == nil ? WidgetUI.tx : WidgetUI.dim)
      .lineLimit(1).truncationMode(.tail)
      .help(why.isEmpty ? s : "\(s)\n\nWhy: \(why)")
  }

  private func action(_ title: String, accent: Bool = false, _ f: @escaping () -> Void) -> some View {
    Button(action: f) {
      Text(verbatim: title).font(WidgetUI.sans(13, .semibold)).foregroundStyle(accent ? WidgetUI.cu : WidgetUI.tx)
        .fixedSize()
        .frame(height: L.line)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
  }
}

/// Zegar demona − zegar aplikacji (ms) do odliczania; ustawia kontroler przy każdej migawce.
final class SuperagentDaemonClock: ObservableObject {
  static let shared = SuperagentDaemonClock()
  @Published var offsetMs: Double = 0
}

/// „10 s” — odświeżane raz na sekundę tylko w trakcie odliczania.
struct CountdownSeconds: View {
  let fireAt: Double
  let offsetMs: Double

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { ctx in
      let now = ctx.date.timeIntervalSince1970 * 1000 + offsetMs
      let s = Int(max(0, (fireAt - now) / 1000).rounded(.up))
      Text(verbatim: s > 0 ? "\(s) s" : "Sending…").font(WidgetUI.mono(12)).foregroundStyle(WidgetUI.tx2).fixedSize()
    }
  }
}

/// Pasek odliczania 2 pt na dolnej krawędzi linii (liniowo do `fireAt`), liczony z zegara demona w każdej klatce.
struct CountdownBar: View {
  let fireAt: Double
  let startedAt: Double
  let offsetMs: Double
  var animate = true

  static func fraction(fireAt: Double, startedAt: Double, now: Double) -> Double {
    let total = max(1, fireAt - startedAt)
    return min(1, max(0, (fireAt - now) / total))
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animate)) { ctx in
      let f = CountdownBar.fraction(fireAt: fireAt, startedAt: startedAt,
                                    now: ctx.date.timeIntervalSince1970 * 1000 + offsetMs)
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(WidgetUI.tx.opacity(0.12)).frame(height: L.countBar)
          Capsule().fill(WidgetUI.tx2).frame(width: max(0, g.size.width * f), height: L.countBar)
        }
      }
    }
    .accessibilityHidden(true)
  }
}
