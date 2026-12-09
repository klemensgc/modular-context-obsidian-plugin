// `modularos show add-folder`: najpierw karta aplikacji przy wcięciu („Choose folder…” / „Not now”, bez klawiszy,
// przycisk czynny po przerwie), a systemowe okno wyboru folderu dopiero po kliknięciu „Choose folder…”. Okno systemu
// przejmuje klawiaturę i bierze Enter jako „Choose”, więc nie może się otworzyć pod ręką człowieka, który pisze gdzie
// indziej. Wołający nie podaje ścieżki i jej nie dostaje: `start()` nie ma ścieżki, a wynik (`plus.add-folder`) to
// wyłącznie zamknięta lista stanów. Projekt powstaje dopiero po wyborze człowieka w oknie (`pick` z wybraną ścieżką),
// tą samą drogą co „Choose folder…” przy „+” (`add`). Jedno naraz: kolejne `start()` przy karcie albo otwartym oknie
// niczego nie otwiera.
// Wątek główny; `ask`, `pick` i `add` oddają wynik na wątku głównym.
import Foundation

/// Wynik ostatniego wyboru folderu (wartość klucza `plus.add-folder`).
public enum AgentAddFolderResult: String, CaseIterable, Sendable {
  case none, waiting, added, cancelled, failed
}

public final class AgentAddFolder {
  public private(set) var result: AgentAddFolderResult = .none
  /// Systemowy wybór folderu: ścieżka wybrana przez człowieka albo nil (okno zamknięte bez wyboru).
  private let pick: (@escaping (String?) -> Void) -> Void
  /// Dodanie projektu z folderu wybranego w oknie; `true` = projekt dodany.
  private let add: (String, @escaping (Bool) -> Void) -> Void
  /// Odpowiedź karty, gdy człowiek nie kliknął „Choose folder…” (np. `notNow`, `timeout`).
  public var onDeclined: (AppAskAnswer) -> Void = { _ in }

  public init(pick: @escaping (@escaping (String?) -> Void) -> Void, add: @escaping (String, @escaping (Bool) -> Void) -> Void) {
    self.pick = pick
    self.add = add
  }

  /// Karta albo okno wyboru stoi.
  public var open: Bool { result == .waiting }

  /// Stawia kartę (`ask`); okno wyboru otwiera dopiero odpowiedź `clicked`. Każda inna odpowiedź (Not now, termin,
  /// pełna kolejka, brak wcięcia) = `cancelled` bez okna. `false` = karta albo okno już stoi (nic nowego).
  @discardableResult
  public func start(ask: (@escaping (AppAskAnswer) -> Void) -> Void) -> Bool {
    guard !open else { return false }
    result = .waiting
    ask { [weak self] answer in
      guard let self, self.result == .waiting else { return }
      guard answer == .clicked else {
        self.result = .cancelled
        self.onDeclined(answer)
        return
      }
      self.pick { [weak self] path in
        guard let self else { return }
        guard let path, !path.isEmpty else { self.result = .cancelled; return }
        self.add(path) { [weak self] ok in self?.result = ok ? .added : .failed }
      }
    }
    return true
  }
}
