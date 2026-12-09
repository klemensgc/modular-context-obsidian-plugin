// Krok „Say something”: fala testu mikrofonu w szerokości kolumny (`MicMeter`: 57 słupków, obwiednia, krycie 0,35…1;
// cisza = kropki w barwie przygaszonej). Wiersze kroku (wejście, test, wariant głosu) składa `GuideColumns.mic`.
// Test startuje dopiero gestem po pokazaniu, czego słucha (`OnboardingController.startMicTest`).
import MOCore
import SwiftUI

struct GuideMeter: View {
  let meter: MicMeter
  let silent: Bool

  var body: some View {
    let width = WindowTokens.column - 2 * WindowTokens.insetSide - SurfaceTokens.signColumn
    let n = CGFloat(MicMeter.bars)
    let gap = SurfaceTokens.keyWordGap / 2
    let bar = max(1, (width - (n - 1) * gap) / n)
    let k = CGFloat(SurfaceTokens.bodyLeading * 3) / CGFloat(MicMeter.maxHeight)
    let h = meter.heights
    let o = meter.opacities
    HStack(alignment: .center, spacing: gap) {
      ForEach(0..<MicMeter.bars, id: \.self) { i in
        RoundedRectangle(cornerRadius: bar / 2)
          .fill(silent ? SurfaceUI.muted : SurfaceUI.working)
          .opacity(silent ? 1 : o[i])
          .frame(width: bar, height: silent ? bar : max(bar, CGFloat(h[i]) * k))
      }
    }
    .frame(height: CGFloat(SurfaceTokens.bodyLeading * 3))
    .padding(.leading, SurfaceTokens.signColumn)
    .animation(.linear(duration: 0.08), value: meter)
    .accessibilityLabel(silent ? "Microphone: nothing coming in" : "Microphone level")
  }
}

extension GuideColumns {
  static func mic(_ m: inout GuideColumnModel, _ i: GuideColumnInput, device: String, silent: Bool, voice: OnbVoiceNote?) {
    let state = i.flow?.mic
    let value: String
    switch state {
    case .listening(heard: true)?: value = "hearing you"
    case .silent?: value = "nothing coming in"
    default: value = i.micOn ? "listening" : "off"
    }
    m.lines.append(GuideLine(id: "input", label: "input", value: device,
                             help: [AboutHelpLine("The test listens to \(device). Change opens System Settings › Sound › Input.")],
                             keys: [GuideKey(kind: .enter, word: "change input", act: .onb(.changeInput))]))
    var test = GuideLine(id: "mic", label: "mic test", value: value, tone: silent ? .amber : .tx2,
                         help: [AboutHelpLine("Listens to \(device) and moves the bars. Nothing is recorded, kept or sent. It stops when you leave this step.", .tx)])
    if !i.micOn { test.keys = [GuideKey(kind: .cmdEnter, word: "start mic test", act: .startMic)] }
    m.lines.append(test)
    if i.micOn { m.top = .meter(silent: silent) }
    if silent {
      m.notes.append(AboutHelpLine(OnboardingCopy.silentTitle, .tx))
      m.notes += OnboardingCopy.silentTips.enumerated().map { AboutHelpLine("\($0.offset + 1). \($0.element)") }
    }
    if let v = voice {
      var l = GuideLine(id: "voice", label: "voice", value: v.action == nil ? "" : "needs you", tone: .amber,
                        help: [AboutHelpLine(v.text, .tx)])
      if let b = v.action {
        l.keys = [GuideKey(kind: .cmdEnter, word: name(b.label), act: .onb(b.action))]
      }
      m.lines.append(l)
    }
    m.initialFocus = i.micOn ? "a:primary" : "mic"
  }
}
