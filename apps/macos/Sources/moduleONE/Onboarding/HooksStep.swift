// Krok „Connect your agents” w kolumnie: wiersze Claude Code i sesji, polecenie instalacji do skopiowania, komunikat
// stanu (błąd zostaje widoczny), lista sesji do ponownego uruchomienia. Podgląd → zapis → cofnięcie hooków prowadzi
// `OnboardingFlow`; zapis, poprawka i cofnięcie to główna zmiana ekranu pod `⌘↵`, a zdanie o tym, co zmieni zapis
// (pliki w całości, z podglądu na sucho), stoi w stałej stopce poza przewijaniem. „show changes” to ekran kolumny.
import MOCore

extension GuideColumns {
  // MARK: hooki

  static func hooks(_ m: inout GuideColumnModel, _ i: GuideColumnInput) {
    guard let flow = i.flow else { return }
    switch flow.state(of: .hooks) {
    case .needsAction(.installHooks), .needsAction(.confirmHint):
      if let p = i.preview {
        // Co zmieni zapis, w całości i przy każdym fokusie: stała stopka zamiast zdania w treści.
        m.footer = [AboutHelpLine(p.sentence, .tx)]
        m.notes.removeAll { $0.text == OnboardingCopy.hooksSmall }
      }
    case .needsAction(.confirmUndo):
      if let p = i.preview {
        let paths = p.files.map(\.path).joined(separator: " and ")
        m.footer = [AboutHelpLine("Removes the modularOS entries from \(paths). Your own hooks stay.", .tx)]
      }
    default: break
    }
  }

  static func diff(_ i: GuideColumnInput, path: [String]) -> GuideColumnModel {
    let text = i.preview?.diff ?? i.screen.diff ?? ""
    let all = text.isEmpty ? ["No changes."] : text.components(separatedBy: "\n")
    var m = GuideColumnModel(header: WindowHeader(path: path + ["changes"]), escape: .diff)
    m.lead = [AboutHelpLine("Changes to the settings file, in full. Nothing is written here.")]
    m.diffLines = Array(all.dropFirst(min(i.diffTop, max(0, all.count - 1))))
    return m
  }
}
