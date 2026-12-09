// Włączenie Multiplayera przez polecenie `modularos` (po kliknięciu karty pytania): skutek gestu przychodzi później
// niż sam gest. `enableFromPanel()` zapisuje przełącznik w pęku kluczy od razu, ale stan „włączone na tym Macu”
// pojawia się dopiero po odczycie pęku w tle, sprawdzeniu paczki aplikacji i ramce klucza do usługi. Wykonawca czeka
// więc na ustalenie stanu (jak „Let people reach this Mac”) z limitem mieszczącym się w terminie pytania i polecenia.
//   · włączone → zmiana przyjęta (sprawdzenie po zmianie potwierdzi ją tym samym odczytem);
//   · pęk kluczy czeka na człowieka po limicie → `keychain-waiting`, a przełącznik zostaje (włączenie dokończy się po
//     odpowiedzi człowieka, który już kliknął zgodę): żadnego zapisu `enabled:false`;
//   · pęk kluczy nie dał przeczytać wpisu po zapisie przełącznika → `keychain-denied`, też bez zapisu `enabled:false`
//     (przełącznik zostaje, włączenie dokończy się po udanym odczycie);
//   · pęk kluczy nie dał zapisać przełącznika przy samym geście → `apply-error` (nic nie zapisane, nic do dokończenia);
//   · paczka aplikacji nie przeszła sprawdzenia → `apply-error` (przełącznik wraca, bo włączyć się nie da);
//   · nic z tego po limicie → przyjęte bez potwierdzenia, a sprawdzenie po zmianie cofa je z `not-confirmed`.
import Foundation

public enum AgentMultiplayerConfirm {
  /// Najdłużej czeka wykonawca na skutek gestu (karta pytania 120 s + to < termin `app.do` 130 s < polecenie 140 s).
  public static let limit: TimeInterval = 8
  /// Co ile sprawdza stan.
  public static let every: TimeInterval = 0.1

  /// Krok oczekiwania na podstawie stanu kontrolera.
  public enum Step: Equatable, Sendable {
    case enabled
    case wait
    case fail(AppOpsCause, undo: Bool)
  }

  /// Czysta decyzja: co znaczy bieżący stan po geście. `vaultKnown` = był już odczyt pęku w tym przebiegu aplikacji.
  public static func step(_ s: MultiplayerController.Status, gate: KeyGateDecision?, vaultKnown: Bool) -> Step {
    if s.enabledOnThisMac { return .enabled }
    if s.awaitingKeychain { return .wait }
    if vaultKnown, s.vault == .unreadable { return .fail(.keychainDenied, undo: false) }
    if case .deny? = gate { return .fail(.applyError, undo: true) }
    return .wait
  }

  /// Wynik po limicie: pęk wciąż czeka na człowieka = `keychain-waiting`; inaczej nil (sprawdzenie po zmianie
  /// zobaczy „off” i cofnie z `not-confirmed`).
  public static func afterLimit(_ s: MultiplayerController.Status) -> AppOpsCause? {
    s.awaitingKeychain ? .keychainWaiting : nil
  }

  /// Błąd zapisu przełącznika w pęku przy samym geście jako przyczyna: przełącznik nie jest zapisany, więc nic nie
  /// włączy się samo (`keychain-denied` mówi, że włączenie dokończy się po odczycie pęku, i jest tylko dla odczytu).
  public static func cause(_ e: MultiplayerVaultError) -> AppOpsCause {
    switch e {
    case .saveFailed, .unavailable, .needsReset: return .applyError
    }
  }

  /// Gest włączenia i czekanie na jego skutek. `done(nil)` = włączone albo limit bez przyczyny (wtedy decyduje
  /// sprawdzenie po zmianie); `done(cause)` = porażka z przyczyną. `after` planuje następne sprawdzenie (aplikacja:
  /// kolejka główna), `clock` liczy limit w sekundach. Wołane na wątku kontrolera.
  public static func enable(_ c: MultiplayerController, limit: TimeInterval = limit, every: TimeInterval = every,
                            clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                            after: @escaping (TimeInterval, @escaping () -> Void) -> Void = { s, f in
                              DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
                            },
                            done: @escaping (AppOpsCause?) -> Void) {
    if let e = c.enableFromPanel() { return done(cause(e)) }
    let end = clock() + limit
    func check() {
      switch step(c.status, gate: c.gateDecision, vaultKnown: c.vaultKnown) {
      case .enabled: return done(nil)
      case let .fail(why, undo):
        if undo { c.disableFromPanel() }
        return done(why)
      case .wait:
        guard clock() < end else { return done(afterLimit(c.status)) }
        after(every, check)
      }
    }
    check()
  }
}
