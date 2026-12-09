// „Ask for context”: gotowe zdanie promptu do agenta na innym Twoim Macu. Klik w „Ask for context” przy agencie,
// który może przyjąć prompt (`canTake`), otwiera szkic z tym tekstem i tym adresatem; nic nie wychodzi, dopóki człowiek
// sam nie kliknie Send (dalej ta sama droga co każdy szkic: `own/preview`, potem `own/send`). Odpowiedź wraca do
// podglądu po prawej z „Copy answer”. Szablon prosi o krótkie streszczenie bez treści plików i bez sekretów; nie
// niesie nazw, ścieżek ani wartości z tego Maca.
import Foundation

public enum OwnContextPrompt {
  /// Słowo przycisku przy agencie.
  public static let button = "Ask for context"

  /// Jedna stała szablonu (po angielsku, jak cały interfejs).
  public static let text = "Give me a short summary of this session so I can continue on another Mac: "
    + "the goal, what is done, what is left, and what I need to know to carry on. "
    + "Keep it to a few lines. Leave out file contents, keys, passwords and any other secrets."

  /// Agent może dostać to pytanie: pisze się do niego z innego Maca (nie Codex) i właśnie przyjmuje prompty.
  public static func offered(_ a: OwnAgent) -> Bool { RightSurface.takesPrompts(a) && a.canTake && !a.pending }
}
