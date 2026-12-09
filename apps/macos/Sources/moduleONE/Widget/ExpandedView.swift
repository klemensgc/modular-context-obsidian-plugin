// Treść rozwiniętej skorupy (WP-DESKTOP DT-6/DT-7/DT-13; K0-79…K0-81; makiety `Notch-najechanie`, `-przypiety`,
// `-bez-obserwowanego`, `-alarm-gotowe`, `-alarm-pyta`, `-porazka`): tarcza obserwowanego (44 pt) z nazwą, linią
// albo etykietą i rogiem (czas / „1 OF N”), linia pytania z „Answer”, kreska, jedna linia „kto czeka” z „Answer”,
// wiersz Glauki. Odstępy i wysokości z `WidgetLayout` (ta sama tabela liczy wysokość skorupy). Teksty po angielsku.
import MOCore
import SwiftUI

struct ExpandedView: View {
  let body_: WidgetBody
  var micActive = false
  var micSlot: AnyView?
  /// Wiersz dyktowania toru głosu (`WidgetDictation`, makieta `Notch-dyktowanie`) w miejscu wiersza Glauki; nil =
  /// zwykły wiersz Glauki. Wpina integrator (DT-22).
  var dictation: AnyView?
  var animate = true
  let actions: WidgetActions

  var body: some View {
    VStack(alignment: .leading, spacing: WidgetLayout.gap) {
      if !body_.tabs.isEmpty { tabsLine(body_.tabs) }
      if let h = body_.head { head(h) }
      if let q = body_.question {
        HStack(spacing: 10) {
          Text(q.text).font(WidgetUI.sans(15)).foregroundStyle(WidgetUI.tx).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
          WidgetTextAction(title: "Answer") { actions.answer(q.agentId, q.alarmKey) }
        }
        .padding(.leading, WidgetLayout.questionIndent)
        .frame(height: WidgetLayout.row)
        .padding(.top, -WidgetLayout.questionPull)       // zajmuje 24 pt, przylega do tarczy (makieta `margin-top:-4px`)
      }
      if body_.divider {
        Rectangle().fill(WidgetUI.hairline).frame(height: WidgetLayout.divider)
      }
      if let w = body_.waiting { waiting(w) }
      if body_.hasGlaukaRow {
        if let dictation {
          dictation.frame(maxWidth: .infinity, alignment: .leading)
        } else {
          GlaukaLine(line: body_.glauka, trailing: body_.trailing, micActive: micActive, micSlot: micSlot,
                     actions: actions)
        }
      }
    }
    .padding(.top, body_.head != nil ? WidgetLayout.padTop : WidgetLayout.padTopNoHead)
    .padding(.bottom, WidgetLayout.padBottom)
    .padding(.horizontal, WidgetLayout.padSide)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func head(_ h: WidgetHead) -> some View {
    HStack(alignment: .center, spacing: 14) {
      FocusRing(head: h, animate: animate)
      VStack(alignment: .leading, spacing: 3) {
        Text(h.name.isEmpty ? "Agent" : h.name)
          .font(WidgetUI.sans(16, .semibold)).foregroundStyle(WidgetUI.tx)
          .lineLimit(1).truncationMode(.tail)
        if h.label {
          Text(h.status.uppercased())
            .font(WidgetUI.mono(13, .medium)).tracking(WidgetUI.monoTracking())
            .foregroundStyle(h.hue.color).lineLimit(1)
        } else if !h.status.isEmpty {
          Text(h.status).font(WidgetUI.sans(14)).foregroundStyle(WidgetUI.tx2).lineLimit(1).truncationMode(.tail)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let c = h.corner {
        corner(c, cycles: h.cornerCycles)
          .frame(height: WidgetLayout.head, alignment: .top)
      }
    }
    .frame(height: WidgetLayout.head)
  }

  @ViewBuilder private func corner(_ c: String, cycles: Bool) -> some View {
    let t = Text(c).font(WidgetUI.mono(13)).tracking(WidgetUI.monoTracking()).foregroundStyle(WidgetUI.dim)
      .padding(.top, 4)
    if cycles {
      Button(action: actions.nextAlarm) { t.contentShape(Rectangle()) }.buttonStyle(.plain)
        .accessibilityLabel("Next alert")
    } else {
      t
    }
  }

  /// Nazwy tabów pod kropkami prawego skrzydła (WIDGET2): „● Main  ● Docs  ● Deck”, jedna linia, do prawej.
  private func tabsLine(_ tabs: [WidgetTabLabel]) -> some View {
    HStack(spacing: 10) {
      Spacer(minLength: 0)
      ForEach(Array(tabs.enumerated()), id: \.offset) { _, t in
        HStack(spacing: 5) {
          WidgetDotView(hue: t.hue, dimmed: t.dimmed)
          Text(verbatim: t.name).font(WidgetUI.mono(12)).foregroundStyle(t.dimmed ? WidgetUI.dim : WidgetUI.tx2)
            .lineLimit(1).truncationMode(.tail)
        }
      }
    }
    .frame(height: WidgetLayout.tabsRow)
    .accessibilityElement(children: .combine)
  }

  private func waiting(_ w: WidgetWaitingLine) -> some View {
    HStack(spacing: 10) {
      WidgetDotView(hue: w.tone == .fail ? .red : .amber).padding(.horizontal, 3)
      let name = Text(verbatim: w.name.isEmpty ? "Agent" : w.name).foregroundStyle(WidgetUI.tx)
      let rest = Text(verbatim: w.text.isEmpty ? "" : " " + w.text).foregroundStyle(WidgetUI.dim)
      Text("\(name)\(rest)")
        .font(WidgetUI.sans(14))
        .lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if w.more > 0 {
        Text("+\(w.more)").font(WidgetUI.mono(13)).foregroundStyle(WidgetUI.dim)
      }
      WidgetTextAction(title: "Answer") { actions.answer(w.agentId, nil) }
    }
    .frame(height: WidgetLayout.row)
  }
}
