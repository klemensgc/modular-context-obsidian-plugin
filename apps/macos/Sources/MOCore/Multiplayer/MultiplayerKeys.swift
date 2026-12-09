// Zdarzenie klawiatury panelu Settings › Multiplayer bez AppKit i SwiftUI: widok przepisuje `KeyPress` na
// `MPKeyEvent`, a `MultiplayerPanel.key` decyduje, czy to znak w polu tekstu, czy pozycja linii klawiszy.
//
// Zasady (testy w `MultiplayerQuestionTests`):
//   · w polu tekstu (odpowiedź, powód odmowy, `add a Mac`, `add a person`, nazwa osoby) spacja jest zwykłym znakiem;
//     skrót `space` działa tylko poza polem;
//   · powtórzenie klawisza (przytrzymanie) pisze i kasuje w polu i przesuwa fokus, ale nigdy nie robi niczego z linii
//     klawiszy: przytrzymany `⌘↵`, `↵`, `⌘⌫` czy `esc` działa raz, jak pojedynczy gest;
//   · `⌘V` wkleja do pola tekst ze schowka (tak samo jak pisanie).
import Foundation

public struct MPKeyEvent: Equatable, Sendable {
  public enum Key: Equatable, Sendable { case up, down, escape, tab, enter, delete, space, character }
  public var key: Key
  /// Znaki z klawiatury (dla `.character`).
  public var characters: String
  public var command: Bool
  public var shift: Bool
  /// Powtórzenie przytrzymanego klawisza.
  public var isRepeat: Bool

  public init(_ key: Key, _ characters: String = "", command: Bool = false, shift: Bool = false, isRepeat: Bool = false) {
    self.key = key
    self.characters = characters
    self.command = command
    self.shift = shift
    self.isRepeat = isRepeat
  }

  /// Litera albo inny znak bez modyfikatora (`MPKeyEvent.text("a")`).
  public static func text(_ s: String, isRepeat: Bool = false) -> MPKeyEvent { MPKeyEvent(.character, s, isRepeat: isRepeat) }

  /// Klawisz z jego znaku (`KeyPress.key.character` w widoku): strzałki i klawisze funkcyjne mają znaki z obszaru
  /// prywatnego (`U+F700`…), Enter `\r`, Backspace `U+007F`, Esc `U+001B`, Tab `\t`, spacja `" "`.
  public static func key(for c: Character) -> Key {
    switch c {
    case "\u{F700}": return .up
    case "\u{F701}": return .down
    case "\u{1B}": return .escape
    case "\t", "\u{19}": return .tab
    case "\r", "\n", "\u{3}": return .enter
    case "\u{7F}", "\u{8}": return .delete
    case " ": return .space
    default: return .character
    }
  }

  /// Zdarzenie z tego, co niesie `KeyPress` (znak klawisza, znaki, modyfikatory, faza).
  public static func from(key c: Character, characters: String, command: Bool = false, shift: Bool = false,
                          isRepeat: Bool = false) -> MPKeyEvent {
    MPKeyEvent(key(for: c), characters, command: command, shift: shift, isRepeat: isRepeat)
  }
}

/// Co panel robi z jednym zdarzeniem klawiatury.
public enum MPKeyRoute: Equatable, Sendable {
  case press(MPStroke)
  case type(String)
  case backspace
  case paste
  /// Zdarzenie wzięte, nic się nie dzieje (powtórzenie klawisza z linii klawiszy).
  case swallow
  /// Zdarzenie nie dla panelu (system robi swoje, np. `⌘W`).
  case ignore

  /// - Parameter textField: fokus stoi w polu tekstu (ekran pytania albo pole w sekcji).
  public static func of(_ e: MPKeyEvent, textField: Bool) -> MPKeyRoute {
    if e.isRepeat {
      switch e.key {
      case .up: return .press(.up)
      case .down: return .press(.down)
      case .delete where !e.command: return textField ? .backspace : .swallow
      case .space where !e.command: return textField ? .type(" ") : .swallow
      case .character where !e.command: return textField ? typed(e.characters) : .swallow
      default: return .swallow
      }
    }
    switch e.key {
    case .up: return .press(.up)
    case .down: return .press(.down)
    case .escape: return .press(.esc)
    case .tab: return .press(.tab)
    case .enter: return .press(e.command ? .cmdEnter : (e.shift ? .shiftEnter : .enter))
    case .delete: return e.command ? .press(.cmdDelete) : .backspace
    case .space:
      if e.command { return .ignore }
      return textField ? .type(" ") : .press(.space)
    case .character:
      if e.command {
        switch e.characters.lowercased() {
        case "c": return .press(.cmdC)
        case "r": return .press(.cmdR)
        case "g": return .press(.cmdG)
        case ".": return .press(.cmdPeriod)
        case "v": return .paste
        default: return .ignore
        }
      }
      return typed(e.characters)
    }
  }

  /// Znaki do pola; sterujące i klawisze funkcyjne (strzałki w bok, Home, F1…: obszar `U+F700`–`U+F8FF`) nie są tekstem.
  private static func typed(_ s: String) -> MPKeyRoute {
    guard !s.isEmpty, s.unicodeScalars.allSatisfy({
      !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value)
    }) else { return .ignore }
    return .type(s)
  }
}
