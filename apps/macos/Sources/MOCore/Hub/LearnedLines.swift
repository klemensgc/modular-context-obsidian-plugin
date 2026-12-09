// Onboarding 2, pakiet A (projekt.md §4.3): „Here's what I learned” bez wywołania modelu. Linia 1 jest policzona
// (projekty z największą liczbą promptów), linie 2–5 to tytuły notatek z vaultu dosłownie, w kolejności z usługi
// (preferencje o pewności high, najnowsza decyzja, temat z największą liczbą źródeł), ze znacznikiem typu.
import Foundation

public struct LearnedLine: Equatable, Sendable {
  public var text: String
  public var tag: String?
}

public enum LearnedLines {
  public static func projectsSentence(_ top: [String]) -> String? {
    let t = top.filter { !$0.isEmpty }.prefix(3)
    switch t.count {
    case 0: return nil
    case 1: return "All of this work is in \(t[0])."
    case 2: return "Most of your work is in \(t[0]) and \(t[1])."
    default: return "Most of your work is in \(t[0]), \(t[1]) and \(t[2])."
    }
  }

  public static func tag(_ n: LearnNote) -> String {
    switch n.type {
    case .preference: return n.confidence.map { "preference · \($0)" } ?? "preference"
    case .decision: return n.date.map { "decision · \(HubCopy.dayMonth($0))" } ?? "decision"
    case .topic: return "topic"
    }
  }

  /// Najwyżej 5 linii: zdanie o projektach + do 4 notatek.
  public static func make(_ l: LearnStatus.Learned) -> [LearnedLine] {
    var out: [LearnedLine] = []
    if let s = projectsSentence(l.topProjects) { out.append(LearnedLine(text: s, tag: nil)) }
    for n in l.notes.prefix(4) { out.append(LearnedLine(text: n.title, tag: tag(n))) }
    return out
  }
}
