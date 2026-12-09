// Ekran „Better voice (optional)” po teście mikrofonu w kolumnie: klucz ElevenLabs (pole hasłowe w wierszu → pęk kluczy,
// potem tylko maska; `⌘⌫` usuwa), przełącznik superagenta (spacja, domyślnie wyłączony) i test głosu (`⌘↵`: zdanie
// idzie do ElevenLabs, gdy klucz jest). Treść z `OnboardingScreen.betterVoice` (MOCore).
import MOCore

extension GuideColumns {
  static func betterVoice(_ m: inout GuideColumnModel, _ pane: VoiceKeyPane, editing: String?) {
    let masked = pane.key.masked
    var key = GuideLine(id: "key", label: VoicePaneCopy.keyTitle, value: masked ?? (pane.key == .unreadable ? "can't read" : "not set"),
                        tone: masked == nil ? .dim : .tx2,
                        help: [AboutHelpLine(VoicePaneCopy.keySub(pane), pane.invalid != nil || pane.key == .unreadable ? .amber : .tx2)],
                        keys: [GuideKey(kind: .enter, word: masked == nil ? "paste key" : "replace key", act: .edit("key"))])
    if pane.key.present { key.keys.append(GuideKey(kind: .cmdDelete, word: "remove key", act: .onb(.betterVoice(.remove)))) }
    key.secretField = editing == "key"
    m.lines.append(key)
    if masked != nil {
      m.lines.append(GuideLine(id: "superagent", label: "superagent may use this key", value: pane.key.superagent ? "on" : "off",
                               help: [AboutHelpLine(VoicePaneCopy.superagentSub)],
                               keys: [GuideKey(kind: .space, word: pane.key.superagent ? "turn off" : "turn on",
                                               act: .onb(.betterVoice(.superagent(!pane.key.superagent))))]))
    }
    let sends = pane.usesCloud
    m.lines.append(GuideLine(id: "test", label: "test voice", value: pane.test == .idle ? "" : "played",
                             help: [AboutHelpLine(sends ? "Says one short sentence. The sentence is sent to ElevenLabs with your key."
                                                        : "Says one short sentence with the voice of this Mac. Nothing is sent.", .tx)],
                             keys: [GuideKey(kind: .cmdEnter, word: "test voice", act: .onb(.betterVoice(.test)))]))
    if let t = VoicePaneCopy.testLine(pane.test) { m.notes.append(AboutHelpLine(t, .tx)) }
    m.initialFocus = "key"
  }
}
