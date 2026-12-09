// Krok „A few permissions” w kolumnie: wiersz na zgodę (nadana, do nadania, wyłączona, czeka na poprzednią,
// pominięta). Kolejność, stany i teksty liczy `OnboardingScreen.permissionRow` (MOCore) z `OnboardingFlow.permissionRows`.
// Pełna nazwa zgody tak, jak pokazuje ją macOS, i to, co zrobi system po prośbie, stoją w pomocy wiersza z fokusem
// przed prośbą; prośba systemowa tylko `⌘↵` albo klik w wiersz z fokusem. Odmowa zostaje widoczna („turned off”,
// zdanie, co włączyć w Ustawieniach systemowych).
import MOCore

extension GuideColumns {
  // MARK: zgody

  /// Pełna nazwa zgody tak, jak pokazuje ją macOS, i co zrobi system po prośbie.
  static func permissionHelp(_ title: String) -> [AboutHelpLine] {
    switch title {
    case "Microphone":
      return [AboutHelpLine("macOS asks: “modularOS” would like to access the microphone. You choose Allow or Don’t Allow.", .tx)]
    case "Speech Recognition":
      return [AboutHelpLine("macOS asks: “modularOS” would like to access Speech Recognition. You choose Allow or Don’t Allow.", .tx)]
    case "Accessibility":
      return [AboutHelpLine("macOS asks to let “modularOS” control this computer using accessibility features, then opens System Settings › Privacy & Security › Accessibility, where you switch modularOS on.", .tx)]
    case "Input Monitoring":
      return [AboutHelpLine("macOS asks to let “modularOS” receive keystrokes from any application, then opens System Settings › Privacy & Security › Input Monitoring. modularOS may have to quit and reopen; setup picks up here.", .tx)]
    default: return []
    }
  }

  static func permissionLine(_ r: OnbRow) -> GuideLine {
    var l = GuideLine(id: "p:\(r.id)", label: r.title.lowercased())
    let purpose = AboutHelpLine("\(r.title). \(r.subtitle)", r.hint ? .tx : .tx2)
    switch r.trailing {
    case let .status(text, tone, _):
      l.value = text.lowercased()
      l.tone = tone == .ok ? .tx2 : .dim
      l.help = [purpose]
    case let .button(b):
      if !b.enabled {
        l.value = "waits"
        l.tone = .dim
        l.enabled = false
        l.help = [purpose, AboutHelpLine("Asked after the one above.", .dim)]
      } else if b.label == "Allow" {
        l.value = "allow"
        l.tone = .amber
        l.help = [purpose] + permissionHelp(r.title)
        l.keys = [GuideKey(kind: .cmdEnter, word: "allow \(r.title)", act: .onb(b.action))]
      } else {
        l.value = "turned off"
        l.tone = .amber
        // Zdanie wiersza mówi już, co włączyć w Ustawieniach systemowych (bez drugiego, tego samego zdania).
        l.help = [purpose]
        l.keys = [GuideKey(kind: .enter, word: "open settings", act: .onb(b.action))]
      }
    case .none:
      l.help = [purpose]
    }
    return l
  }
}
