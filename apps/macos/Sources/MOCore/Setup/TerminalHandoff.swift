// Przekazanie kroku do Terminala (WP-ENABLER §2.3, §2.6): kroki `run: terminal` (`clt`, `brew`, `claude-login`,
// `gh-login`) biegną w Terminal.app, bo potrzebują monitu `sudo` albo przeglądarki, a hasło nie może przejść przez
// proces aplikacji. Aplikacja zapisuje plik `.command` z jedną linią `modularos-setup fix <id> --events <plik>`,
// otwiera go przez `open -a Terminal` (bez zgody Automatyzacji) i czyta plik zdarzeń, żeby pokazać postęp u siebie.
//
// Terminal nie dziedziczy środowiska aplikacji, więc zmienne piaskownicy i repo (`MO_SETUP_ROOT`, `MO_SETUP_HOME`,
// `MO_SETUP_NOW`, `MO_SETUP_SANDBOX_ONLY`, `MO_REPO`, `MO_REPO_DIR`), które `SetupEngineLocator.environment` daje
// procesom silnika, idą w tej samej linii jako przedrostek przypisań powłoki (`NAZWA='wartość' '<silnik>' fix …`).
// Bez tego próba aplikacji w piaskownicy uruchomiłaby w Terminalu prawdziwy krok na prawdziwym systemie.
//
// Tu tylko treść pliku (cytowanie argumentów dla powłoki, odrzucenie znaków, których nie da się bezpiecznie
// zapisać w jednej linii) i czytnik pliku zdarzeń od podanego przesunięcia, który przesuwa się wyłącznie o pełne
// wiersze. Niczego nie uruchamia i niczego nie zapisuje.
import Foundation

public enum TerminalHandoffError: Error, Equatable, Sendable {
  /// Ścieżka nie jest absolutna albo ma znak sterujący, nowy wiersz, NUL lub znak kierunku.
  case badPath
  /// Krok nie biegnie w Terminalu (`run: direct`) — aplikacja woła go sama.
  case notTerminalStep
  /// Wartość przekazywanej zmiennej ma znak sterujący, nowy wiersz, NUL lub znak kierunku.
  case badEnvironment
}

/// Co biegnie w Terminalu: naprawa kroku albo jego cofnięcie (K-7: `undo clt` i `undo brew` wymagają hasła).
public enum TerminalHandoffCommand: String, Equatable, Sendable {
  case fix
  case undo
}

public struct TerminalHandoffPlan: Equatable, Sendable {
  public var step: SetupStepID
  /// Treść pliku `.command` (0700, w prywatnym katalogu tymczasowym aplikacji).
  public var commandFile: String
  /// Plik zdarzeń, który silnik dopisuje (aplikacja tworzy go pusty przed otwarciem Terminala).
  public var eventsPath: String
  /// Linia z pliku, którą pokazuje podgląd „What I'm running”.
  public var commandLine: String
}

public enum TerminalHandoff {
  /// Kroki, które silnik oznacza `run: terminal` (§2.4).
  public static let terminalSteps: Set<SetupStepID> = Set(SetupStepID.allCases.filter { $0.spec.run == .terminal })

  /// Cytowanie dla powłoki POSIX: zawsze w apostrofach, apostrof jako `'\''`.
  public static func quote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
  }

  /// Zmienne silnika, które przechodzą do Terminala (w tej kolejności). Podzbiór
  /// `SetupEngineLocator.passedVariables`: `HOME`, `USER`, `LANG` i reszta są w Terminalu własne, a
  /// `MO_SETUP_ASSUME_TTY` nie przechodzi nigdy (w Terminalu silnik ma prawdziwy terminal).
  public static let passedVariables = ["MO_SETUP_ROOT", "MO_SETUP_HOME", "MO_SETUP_NOW", "MO_SETUP_SANDBOX_ONLY",
                                       "MO_REPO", "MO_REPO_DIR"]

  /// Treść `.command`. `engine` i `events` muszą być ścieżkami absolutnymi bez znaków sterujących. `environment`
  /// to środowisko, z którym aplikacja woła silnik (`SetupEngineClient.environment`); obowiązkowe, żeby żadne
  /// wywołanie nie zgubiło piaskownicy po cichu. Zmienne spoza `passedVariables` są pomijane; obecna zmienna
  /// z pustą wartością przechodzi pusta (silnik traktuje ją jak brak).
  /// Kroki, których cofnięcie biegnie w Terminalu (K-7: polecenia z `sudo`).
  public static let terminalUndoSteps: Set<SetupStepID> = [.clt, .brew]

  public static func plan(step: SetupStepID, engine: String, eventsPath: String, environment: [String: String],
                          command: TerminalHandoffCommand = .fix) throws -> TerminalHandoffPlan {
    switch command {
    case .fix: guard terminalSteps.contains(step) else { throw TerminalHandoffError.notTerminalStep }
    case .undo: guard terminalUndoSteps.contains(step) else { throw TerminalHandoffError.notTerminalStep }
    }
    for p in [engine, eventsPath] {
      guard p.hasPrefix("/"), !SetupFolderRule.hasBadCharacters(p) else { throw TerminalHandoffError.badPath }
    }
    var words: [String] = []
    for k in passedVariables {
      guard let v = environment[k] else { continue }
      guard !SetupFolderRule.hasBadCharacters(v) else { throw TerminalHandoffError.badEnvironment }
      // Nazwa ze stałej listy (bez cytowania, inaczej bash nie uzna słowa za przypisanie), wartość w apostrofach.
      words.append(k + "=" + quote(v))
    }
    let line = (words + [quote(engine), command.rawValue, step.rawValue, "--events", quote(eventsPath)]).joined(separator: " ")
    let file = "#!/bin/bash\n" + line + "\n"
    return TerminalHandoffPlan(step: step, commandFile: file, eventsPath: eventsPath, commandLine: line)
  }
}

/// Czytnik pliku zdarzeń dopisywanego przez silnik w Terminalu. Każde wywołanie czyta od `offset` i zwraca nowe
/// przesunięcie tuż za ostatnim pełnym wierszem — niepełny wiersz zostaje na następny raz.
public struct TerminalEventsReader: Equatable, Sendable {
  public static let maxReadBytes = 1024 * 1024

  public private(set) var offset: UInt64 = 0
  /// Wiersze za długie (pominięte w całości) i wiersze niebędące zdarzeniami.
  public private(set) var overlong = 0
  public private(set) var errors = 0
  private var skipping = false
  private var lineNo = 0

  public init(offset: UInt64 = 0) { self.offset = offset }

  /// Nowe bajty pliku od `offset` (wołający czyta plik; tu tylko cięcie i dekodowanie).
  public mutating func consume(_ data: Data, maxLine: Int = NDJSONLineSplitter.defaultMaxLine) -> [SetupEvent] {
    var out: [SetupEvent] = []
    var start = data.startIndex
    while let nl = data[start...].firstIndex(of: 0x0A) {
      let piece = data[start..<nl]
      offset += UInt64(piece.count + 1)
      if skipping {
        skipping = false
      } else if piece.count > maxLine {
        overlong += 1
      } else if !piece.isEmpty {
        lineNo += 1
        switch SetupEventDecoder.decode(line: Data(piece)) {
        case let .success(e): out.append(e)
        case .failure: errors += 1
        }
      }
      start = data.index(after: nl)
    }
    // Reszta bez LF: zostaje w pliku do następnego odczytu, chyba że już przekroczyła limit wiersza.
    let rest = data.count - (start - data.startIndex)
    if rest > maxLine {
      offset += UInt64(rest)
      if !skipping { overlong += 1 }
      skipping = true
    }
    return out
  }

  /// Odczyt z pliku: do `maxReadBytes` od `offset`. Brak pliku = nic nowego.
  public mutating func read(path: String) -> [SetupEvent] {
    guard let h = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? h.close() }
    do {
      try h.seek(toOffset: offset)
      let d = try h.read(upToCount: TerminalEventsReader.maxReadBytes) ?? Data()
      return consume(d)
    } catch {
      return []
    }
  }
}
