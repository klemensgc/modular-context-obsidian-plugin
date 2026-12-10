// Wysunięcie zwykłego okna aplikacji: czysta decyzja, jakie kroki wykonać (wykonuje `App/WindowRegistry.swift`).
//
// Od macOS 14 aktywacja aplikacji jest kooperatywna: `NSApp.activate()` w aplikacji, która nie jest aktywna, system
// przyjmuje tylko wtedy, gdy aplikacja z przodu sama ustąpi (`yieldActivation`), a w praktyce w aplikacji paska menu
// nie przyjmuje wcale (próba na macOS 26.5.1 z 10.12.2026: w żadnej próbie bez gestu; zgłoszenie FB23508310,
// Sparkle #2889/#2890/#2950, OpenJFX JDK-8348744). Samo `makeKeyAndOrderFront` stawia wtedy okno nad cudzymi oknami, ale bez klawiatury: aplikacja
// zostaje nieaktywna i pierwsze kliknięcie albo dokończona aktywacja cudzej aplikacji przykrywa okno („okno od razu
// z tyłu”).
//
// Standard aplikacji paska menu (Sparkle, Rectangle, Stats, AltTab, Maccy, VibeTunnel, Hammerspoon, Loop): okno, które
// otworzył człowiek, dostaje WYMUSZONĄ aktywację (`activate(ignoringOtherApps: true)`, jedyne API, które na 26.5.1
// aktywowało za każdym razem), `makeKeyAndOrderFront`, `orderFrontRegardless` jako pas bezpieczeństwa i przeniesienie
// na bieżący pulpit. Po 0,5 s kontrola: aplikacja nadal nieaktywna = drabina awaryjna (`followUp`).
//
// Granica: wymuszona aktywacja tylko z człowiekiem po drugiej stronie (gest w aplikacji, skrót, dotyk modułu, klik
// w powiadomienie, okno startowe, jawne polecenie `modularos show/do`). Okno bez człowieka (stoper, zdarzenie usługi)
// nie prosi o aktywację wcale: stoi widoczne nad cudzymi oknami bez klawiatury i podskakuje raz w Docku, tak jak
// ciche okno aktualizacji.
import Foundation

/// Kto wywołał wysunięcie okna.
public enum WindowRaiseCause: String, Equatable, Sendable, CaseIterable {
  /// Wejście człowieka w tej aplikacji, także niewidoczne dla `NSEvent`: klik, klawisz, pozycja menu, skrót Carbon,
  /// dotyk modułu, klik w powiadomienie, ponowne otwarcie aplikacji.
  case gesture
  /// Okno startowe uruchomienia przez człowieka.
  case launch
  /// Jawne polecenie człowieka spoza aplikacji: `modularos show/do` z terminala.
  case command
  /// Bez człowieka: stoper, zdarzenie usługi, odtworzenie okna po automatycznym restarcie.
  case programmatic

  /// Po drugiej stronie stoi człowiek (okno dostaje aktywację i klawiaturę).
  public var human: Bool { self != .programmatic }
}

/// Źródło wysunięcia do logu (zamknięta lista, nigdy tekst swobodny).
public enum WindowRaiseSource: String, Equatable, Sendable, CaseIterable {
  case click, key, menu, hotkey, moduleTouch, notification, reopen, launch, terminal, service, timer, unknown
}

/// Zamiar przechwycony w chwili gestu i niesiony przez asynchroniczną drogę aż do wysunięcia okna.
public struct WindowRaiseIntent: Equatable, Sendable {
  public let cause: WindowRaiseCause
  public let source: WindowRaiseSource
  /// Chwila przechwycenia (sekundy od startu systemu).
  public let at: TimeInterval

  public init(cause: WindowRaiseCause, source: WindowRaiseSource, at: TimeInterval) {
    self.cause = cause
    self.source = source
    self.at = at
  }
}

/// Rozstrzygnięta przyczyna wysunięcia: przyczyna, źródło i czy zamiar człowieka wygasł po drodze.
public struct WindowRaiseResolution: Equatable, Sendable {
  public let cause: WindowRaiseCause
  public let source: WindowRaiseSource
  public let expired: Bool

  public init(cause: WindowRaiseCause, source: WindowRaiseSource, expired: Bool = false) {
    self.cause = cause
    self.source = source
    self.expired = expired
  }
}

/// Krok wysunięcia okna, w kolejności wykonania.
public enum WindowRaiseStep: String, Equatable, Sendable {
  /// Polityka aktywacji `.regular` (Dock, menu główne, ⌘Tab).
  case regularPolicy
  /// Wymuszona aktywacja (`activate(ignoringOtherApps: true)`; drugi raz w następnym obrocie pętli, gdy nadal nieaktywna).
  case forceActivate
  /// Kooperatywna aktywacja aplikacji już aktywnej po zmianie polityki (pasek menu pojawia się dopiero przy niej).
  case activate
  /// Okno z Docka z powrotem na ekran.
  case deminiaturize
  /// `.moveToActiveSpace` na czas wysunięcia: okno z innego pulpitu przychodzi na bieżący.
  case toActiveSpace
  /// `makeKeyAndOrderFront`: okno na wierzch i z klawiaturą, gdy aplikacja jest aktywna.
  case keyAndFront
  /// `orderFrontRegardless`: okno nad oknami innych aplikacji, bez aktywacji.
  case frontRegardless
  /// Zapamiętaj okno: po `didBecomeActive` (raz, w krótkim czasie) jeszcze raz `makeKeyAndOrderFront`.
  case retryOnActivation
  /// Jedno podskoczenie ikony w Docku (`requestUserAttention(.informationalRequest)`), bez aktywacji.
  case attention
}

/// Co zrobić przy kontroli po wysunięciu (`WindowRaise.verifyDelay`).
public enum WindowRaiseFollowUp: String, Equatable, Sendable {
  /// Okno na wierzchu i z klawiaturą (albo nie ma czego poprawiać).
  case none
  /// Aplikacja aktywna, ale żadne jej okno nie ma klawiatury: jeszcze raz `makeKeyAndOrderFront`.
  case rekey
  /// Aplikacja nadal nieaktywna: drugi szczebel aktywacji (`activate(from:)` aplikacji z przodu) i ponowne wysunięcie.
  case reactivate
  /// Oba szczeble zawiodły: podskoczenie w Docku, okno zostaje widoczne bez klawiatury.
  case attention
}

public enum WindowRaise {
  /// Tyle sekund po ostatnim zdarzeniu wejścia w tej aplikacji wysunięcie liczy się jako gest człowieka (drogi
  /// synchroniczne: klik, pozycja menu, klawisz).
  public static let gestureWindow: TimeInterval = 2
  /// Tyle sekund żyje zamiar niesiony przez drogę asynchroniczną (najdłuższe znane czekanie: zaproszenie Multiplayer, 30 s).
  public static let intentWindow: TimeInterval = 120
  /// Tyle sekund po wysunięciu aktywacja aplikacji jeszcze ponawia `makeKeyAndOrderFront` oczekującego okna.
  public static let retryWindow: TimeInterval = 5
  /// Kontrola stanu po wysunięciu (i po każdym szczeblu drabiny).
  public static let verifyDelay: TimeInterval = 0.5

  /// Przyczyna wysunięcia. Jawny zamiar wygrywa (także jawne `.programmatic` nad świeżym wejściem); zamiar człowieka
  /// starszy niż `intentWindow` wygasa do `.programmatic`. Bez zamiaru: ostatnie wejście w aplikacji (`lastInput`,
  /// monitor zdarzeń i `willSendAction` menu) albo wiek bieżącego zdarzenia (`eventAge`, `NSApp.currentEvent` myszy
  /// albo klawisza) w ciągu `gestureWindow` = gest.
  public static func cause(explicit: WindowRaiseIntent?, now: TimeInterval, lastInput: WindowRaiseIntent?,
                           eventAge: TimeInterval?) -> WindowRaiseResolution {
    if let e = explicit {
      if e.cause.human, now - e.at > intentWindow {
        return WindowRaiseResolution(cause: .programmatic, source: e.source, expired: true)
      }
      return WindowRaiseResolution(cause: e.cause, source: e.source)
    }
    if let i = lastInput, case let s = now - i.at, s >= 0, s <= gestureWindow {
      return WindowRaiseResolution(cause: .gesture, source: i.source)
    }
    if let a = eventAge, a >= 0, a <= gestureWindow { return WindowRaiseResolution(cause: .gesture, source: .click) }
    return WindowRaiseResolution(cause: .programmatic, source: .unknown)
  }

  /// Kroki dla stanu okna i aplikacji. `registered` false = okno spoza polityki (panel wyboru folderu): bez zmiany
  /// polityki aktywacji.
  public static func steps(cause: WindowRaiseCause, appActive: Bool, miniaturized: Bool, policyRegular: Bool,
                           registered: Bool = true) -> [WindowRaiseStep] {
    var out: [WindowRaiseStep] = []
    let policyChanges = registered && !policyRegular
    if policyChanges { out.append(.regularPolicy) }
    if appActive {
      // Po przejściu z `.accessory` pasek menu potrafi pojawić się dopiero przy kolejnej aktywacji, także w aktywnej.
      if policyChanges { out.append(.activate) }
      if miniaturized { out.append(.deminiaturize) }
      out.append(.keyAndFront)
      return out
    }
    if cause.human {
      out.append(.forceActivate)
      if miniaturized { out.append(.deminiaturize) }
      out += [.toActiveSpace, .keyAndFront, .frontRegardless, .retryOnActivation]
    } else {
      // Bez człowieka żadnej prośby o aktywację: okno widoczne nad cudzymi oknami, klawiatura zostaje tam, gdzie jest.
      if miniaturized { out.append(.deminiaturize) }
      out += [.keyAndFront, .frontRegardless, .attention]
    }
    return out
  }

  /// Kroki przed alertem albo panelem modalnym (`runModal`) i przed arkuszem bez okna. Blokujący alert poza widokiem
  /// zawiesza aplikację (#343), więc w nieaktywnej aplikacji zawsze bieżący pulpit i `orderFrontRegardless`, a polityka
  /// `.regular` na czas alertu daje do niego drogę przez ⌘Tab.
  public static func modalSteps(cause: WindowRaiseCause, appActive: Bool, policyRegular: Bool) -> [WindowRaiseStep] {
    if appActive { return [.toActiveSpace] }
    var out: [WindowRaiseStep] = policyRegular ? [] : [.regularPolicy]
    if cause.human { out += [.forceActivate, .toActiveSpace, .frontRegardless] }
    else { out += [.toActiveSpace, .frontRegardless, .attention] }
    return out
  }

  /// Kontrola po wysunięciu: `attempt` = numer kontroli (0 = pierwsza). `isKey` liczy klawiaturę okna albo jego
  /// arkusza; `appHasKeyWindow` = jakiekolwiek okno aplikacji ma klawiaturę.
  public static func followUp(cause: WindowRaiseCause, attempt: Int, visible: Bool, appActive: Bool, isKey: Bool,
                              appHasKeyWindow: Bool) -> WindowRaiseFollowUp {
    guard visible, cause.human else { return .none }
    if appActive {
      if isKey { return .none }
      // Klawiaturę ma inne okno tej aplikacji: człowiek zdążył je wybrać, nie zabieramy.
      return appHasKeyWindow ? .none : .rekey
    }
    switch attempt {
    case 0: return .reactivate
    case 1: return .attention
    default: return .none
    }
  }

  /// Czy po aktywacji aplikacji ponowić `makeKeyAndOrderFront` oczekującego okna: tylko w krótkim czasie po wysunięciu,
  /// tylko okno nadal na ekranie i jeszcze bez klawiatury.
  public static func retry(elapsed: TimeInterval, visible: Bool, miniaturized: Bool, isKey: Bool) -> Bool {
    elapsed >= 0 && elapsed <= retryWindow && visible && !miniaturized && !isKey
  }

  /// Polityka aktywacji z liczby zwykłych okien na ekranie albo w Docku: co najmniej jedno = `.regular`.
  public static func regular(openWindows: Int) -> Bool { openWindows > 0 }
}

/// Jedna linia dziennika na wysunięcie (`moduleone-app.log`): stan przed i po kontroli. Bez tytułów, ścieżek, treści
/// i identyfikatorów cudzych aplikacji (log trafia do zgłoszeń) — aplikacja z przodu to tylko `self` / `other` / `none`.
public enum WindowRaiseLog {
  public enum Front: String, Equatable, Sendable { case own = "self", other, none }

  public struct Entry: Equatable, Sendable {
    /// `WindowKind.rawValue`, `ModalKind.rawValue` albo `panel`.
    public var what: String
    public var resolution: WindowRaiseResolution
    public var steps: [WindowRaiseStep]
    public var activeBefore: Bool
    public var frontBefore: Front
    public var activeAfter = false
    public var keyAfter = false
    public var onSpace = false
    public var visible = false
    public var followUps: [WindowRaiseFollowUp] = []
    public var ms = 0

    public init(what: String, resolution: WindowRaiseResolution, steps: [WindowRaiseStep], activeBefore: Bool,
                frontBefore: Front) {
      self.what = what
      self.resolution = resolution
      self.steps = steps
      self.activeBefore = activeBefore
      self.frontBefore = frontBefore
    }
  }

  /// `lifecycle.window raise what=settings cause=command src=terminal steps=… before=inactive/other
  /// after=active,key,space follow=none ms=512` (wygasły zamiar: `cause=programmatic expired`). Wartości bez spacji.
  public static func line(_ e: Entry) -> String {
    let what = e.what.isEmpty ? "unknown" : String(e.what.map { $0 == " " ? "-" : $0 })
    let steps = e.steps.isEmpty ? "none" : e.steps.map(\.rawValue).joined(separator: ",")
    let before = "\(e.activeBefore ? "active" : "inactive")/\(e.frontBefore.rawValue)"
    let after = e.visible
      ? "\(e.activeAfter ? "active" : "inactive"),\(e.keyAfter ? "key" : "nokey"),\(e.onSpace ? "space" : "offspace")"
      : "hidden"
    let follow = e.followUps.isEmpty ? "none" : e.followUps.map(\.rawValue).joined(separator: ",")
    var out = "lifecycle.window raise what=\(what) cause=\(e.resolution.cause.rawValue)"
    if e.resolution.expired { out += " expired" }
    out += " src=\(e.resolution.source.rawValue) steps=\(steps) before=\(before) after=\(after) follow=\(follow) ms=\(e.ms)"
    return out
  }
}
