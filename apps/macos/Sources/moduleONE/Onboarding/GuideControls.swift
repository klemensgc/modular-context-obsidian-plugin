// Ekrany przewodnika w kolumnie (WP-ONBOARDING2 §5.3–5.4): scena z PRAWDZIWYM widgetem (`GuideStage`) w skali
// szerokości kolumny, pod nią linia „◦ Try it: …” (zdanie z „Try it” zastępuje ją w tym samym miejscu), legenda kropek,
// zdania sceny i prawdziwe kontrolki jako wiersze: stan hooków i pluginu, przełącznik dźwięku (spacja), tryb (spacja),
// odnośniki do Ustawień. Dane z `GuideBody` (MOCore), akcje do `OnboardingController.perform`.
import AppKit
import MOCore
import SwiftUI

extension GuideColumns {
  static func guide(_ m: inout GuideColumnModel, _ b: GuideBody) {
    m.top = .stage(tryIt: b.tryIt)
    for e in b.extras {
      switch e {
      case .legend: m.legend = true
      case let .note(t): m.under.append(AboutHelpLine(t, .dim))
      case let .rows(rows): m.lines += rows.map(statusLine)
      case let .sentence(t): m.under.append(AboutHelpLine(t))
      case let .sounds(on):
        m.lines.append(GuideLine(id: "sounds", label: "sounds", value: on ? "on" : "off",
                                 help: [AboutHelpLine(GuideCopy.notifySoundsCaption)],
                                 keys: [GuideKey(kind: .space, word: on ? "turn off" : "turn on", act: .onb(.sounds(!on)))]))
      case let .link(l): m.lines.append(actionLine("a:extra", l))
      case let .modes(selected, restart):
        let all = AppMode.allCases
        let next = all[((all.firstIndex(of: selected) ?? 0) + 1) % all.count]
        var help = [AboutHelpLine(selected.subtitle)]
        if restart { help.append(AboutHelpLine(GuideCopy.finishRestart, .amber)) }
        m.lines.append(GuideLine(id: "mode", label: "mode", value: selected.short, help: help,
                                 keys: [GuideKey(kind: .space, word: "change mode", act: .onb(.mode(next)))]))
      }
    }
    if let l = b.tryLink { m.lines.append(actionLine("a:try", l)) }
  }
}

/// Scena w szerokości kolumny (skala z `WindowTokens`) i linia „Try it” (podpis sceny, gdy scena go ma).
struct GuideStageBlock: View {
  @ObservedObject var stage: GuideStageModel
  let tryIt: String?

  static var scale: CGFloat {
    (WindowTokens.column - 2 * WindowTokens.insetSide) / GuideStageModel.size.width
  }

  var body: some View {
    let k = Self.scale
    let size = GuideStageModel.size
    VStack(alignment: .leading, spacing: 0) {
      GuideStage(model: stage)
        .scaleEffect(k, anchor: .topLeading)
        .frame(width: size.width * k, height: size.height * k, alignment: .topLeading)
      if let t = stage.frame.caption ?? tryIt {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text(verbatim: "◦").foregroundStyle(SurfaceUI.working).frame(width: SurfaceTokens.signColumn, alignment: .leading)
          Text(verbatim: t).foregroundStyle(stage.frame.caption != nil ? SurfaceUI.text : SurfaceUI.value)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(SurfaceUI.body())
        .padding(.top, SurfaceTokens.partGap)
      }
    }
  }
}

/// Legenda kropek: `● working  ● needs you  ● done  ● idle` (kolory kropek widgetu).
struct GuideLegend: View {
  var body: some View {
    let states: [WidgetTabState] = [.working, .needs, .done, .idle]
    HStack(spacing: SurfaceTokens.keySpacing) {
      ForEach(Array(GuideCopy.legend.enumerated()), id: \.offset) { i, t in
        HStack(spacing: SurfaceTokens.keyWordGap) {
          Text(verbatim: "●").foregroundStyle(SurfaceUI.dot(states[i]))
          Text(verbatim: t.lowercased()).foregroundStyle(SurfaceUI.value)
        }
      }
    }
    .font(SurfaceUI.body())
    .padding(.leading, SurfaceTokens.signColumn)
  }
}
