// Wiersz agenta, który odpowiada innym (etap 3, luka z etapu 2): na liście agentów w skorupie, pod linią Auto, z
// `mpRuns` usługi (`/api/agents`). Jedna linia 26 pt: kropka stanu w palecie wcięcia (pracuje = miedź jak inne wiersze
// tablicy, w kolejce = pusta szara obwódka; bez błękitu auto), „Answering Sam”, etap i czas drobno, „Stop”.
// Klik w wiersz otwiera rozmowę z tą osobą pod wcięciem; „Stop” zatrzymuje agenta (`inbox/{id}/stop`, obniżenie
// zaufania bez potwierdzenia). Model: `MPRunLine` (MOCore).
import MOCore
import SwiftUI

private typealias L = WidgetLineLayout

struct MPRunLineView: View {
  let run: MPRunLine
  var more = 0
  var now: Double = Date().timeIntervalSince1970 * 1000
  var open: (String) -> Void = { id in _ = RightSurfaceController.shared.showThread(id) }
  var stop: (String) -> Void = { id in
    MultiplayerClient(transport: LocalMultiplayerTransport(port: { AppConfig.paths.port })).stopAgent(id: id) { _ in }
  }

  /// Barwa kropki stanu z palety wcięcia (nigdy błękit auto): pracuje = miedź, reszta = szarość.
  static func hue(_ state: String) -> WidgetHue { state == "working" ? .cu : .dim }

  var body: some View {
    HStack(spacing: L.gap) {
      // Kropka stanu jak w innych wierszach tablicy: pracuje = miedź, czeka w kolejce = pusta szara obwódka.
      LineDot(hue: Self.hue(run.state), hollow: run.state != "working", ring: WidgetUI.dim).frame(width: L.dot)
      Text(verbatim: run.title).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx).lineLimit(1).fixedSize()
      Text(verbatim: run.detail(now: now) + (more > 0 ? " · +\(more)" : "")).font(WidgetUI.sans(12))
        .foregroundStyle(WidgetUI.dim).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
      Button { stop(run.taskId) } label: {
        Text(verbatim: MPRunLine.stop).font(WidgetUI.sans(13, .semibold)).foregroundStyle(WidgetUI.tx2)
      }
      .buttonStyle(.plain)
      .focusable(false)
      .help("Stop your agent now")
      .accessibilityLabel("Stop answering")
    }
    .padding(.leading, L.lineLead)
    .padding(.trailing, L.lineTrail)
    .frame(height: L.line)
    .contentShape(Rectangle())
    .onTapGesture { if let p = run.peerId { open(p) } }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(run.title)
  }
}
