// Wysunięcie zwykłego okna aplikacji: czysta decyzja, jakie kroki wykonać (wykonuje `App/WindowRegistry.swift`).
//
// Od macOS 14 aktywacja aplikacji jest kooperatywna: `NSApp.activate()` w aplikacji, która nie jest aktywna, system
// może przyjąć później albo wcale. Samo `makeKeyAndOrderFront` porządkuje wtedy okno tylko wśród okien tej aplikacji,
// więc okno ląduje pod oknami aplikacji aktywnej (Terminal, przeglądarka, Finder, Ustawienia systemowe). Plan B:
// `orderFrontRegardless` (okno nad oknami innych aplikacji bez czekania na aktywację) i jednorazowe ponowienie
// `makeKeyAndOrderFront` po `didBecomeActive`, żeby okno dostało klawiaturę.
//
// Granica: plan B tylko wtedy, gdy okno wywołał człowiek (klik w menu paska, w widget, w kartę, w powiadomienie,
// ponowne otwarcie aplikacji z Docka albo Findera) albo gdy aplikacja pokazuje okno startowe. Okno otwierane bez
// gestu (polecenie z terminala, zdarzenie w tle) dostaje to samo co dotąd: kooperatywną aktywację, bez wysuwania
// nad cudze okna. Dzięki temu aplikacja nie zabiera pierwszego planu Terminalowi, który sama otworzyła.
import Foundation

/// Kto wywołał wysunięcie okna.
public enum WindowRaiseCause: String, Equatable, Sendable, CaseIterable {
  /// Gest człowieka w tej aplikacji (klik, klawisz, pozycja menu, powiadomienie, ponowne otwarcie aplikacji).
  case gesture
  /// Okno startowe (pierwsze okno po uruchomieniu aplikacji).
  case launch
  /// Bez gestu: polecenie z terminala, zdarzenie usługi, stoper.
  case programmatic
}

/// Krok wysunięcia okna, w kolejności wykonania.
public enum WindowRaiseStep: String, Equatable, Sendable {
  /// Polityka aktywacji `.regular` (Dock, menu główne, ⌘Tab).
  case regularPolicy
  /// Kooperatywna aktywacja aplikacji (i druga próba w następnym obrocie pętli).
  case activate
  /// Okno z Docka z powrotem na ekran.
  case deminiaturize
  /// `makeKeyAndOrderFront`: okno na wierzch wśród okien aplikacji i z klawiaturą, gdy aplikacja jest aktywna.
  case keyAndFront
  /// `orderFrontRegardless`: okno nad oknami innych aplikacji, bez aktywacji.
  case frontRegardless
  /// Zapamiętaj okno: po `didBecomeActive` (raz, w krótkim czasie) jeszcze raz `makeKeyAndOrderFront`.
  case retryOnActivation
}

public enum WindowRaise {
  /// Tyle sekund po ostatnim zdarzeniu wejścia w tej aplikacji wysunięcie liczy się jako gest człowieka.
  public static let gestureWindow: TimeInterval = 2
  /// Tyle sekund po wysunięciu aktywacja aplikacji jeszcze ponawia `makeKeyAndOrderFront` oczekującego okna.
  public static let retryWindow: TimeInterval = 5

  /// Przyczyna wysunięcia: jawna (start, ponowne otwarcie, powiadomienie) albo z czasu od ostatniego zdarzenia wejścia
  /// w aplikacji (klik w widget, w kartę, pozycja menu). `sinceInput` nil = żadnego zdarzenia jeszcze nie było.
  public static func cause(explicit: WindowRaiseCause?, sinceInput: TimeInterval?) -> WindowRaiseCause {
    if let explicit { return explicit }
    guard let s = sinceInput, s >= 0, s <= gestureWindow else { return .programmatic }
    return .gesture
  }

  /// Kroki dla stanu okna i aplikacji. `registered` false = okno spoza polityki (panel wyboru folderu): bez zmiany
  /// polityki aktywacji.
  public static func steps(cause: WindowRaiseCause, appActive: Bool, miniaturized: Bool, policyRegular: Bool,
                           registered: Bool = true) -> [WindowRaiseStep] {
    var out: [WindowRaiseStep] = []
    let policyChanges = registered && !policyRegular
    if policyChanges { out.append(.regularPolicy) }
    // Po przejściu z `.accessory` pasek menu potrafi pojawić się dopiero przy kolejnej aktywacji, także w aktywnej.
    if !appActive || policyChanges { out.append(.activate) }
    if miniaturized { out.append(.deminiaturize) }
    out.append(.keyAndFront)
    if !appActive && cause != .programmatic {
      out.append(.frontRegardless)
      out.append(.retryOnActivation)
    }
    return out
  }

  /// Czy po aktywacji aplikacji ponowić `makeKeyAndOrderFront` oczekującego okna: tylko w krótkim czasie po wysunięciu,
  /// tylko okno nadal na ekranie i jeszcze bez klawiatury.
  public static func retry(elapsed: TimeInterval, visible: Bool, miniaturized: Bool, isKey: Bool) -> Bool {
    elapsed >= 0 && elapsed <= retryWindow && visible && !miniaturized && !isKey
  }

  /// Polityka aktywacji z liczby zwykłych okien na ekranie albo w Docku: co najmniej jedno = `.regular`.
  public static func regular(openWindows: Int) -> Bool { openWindows > 0 }
}
