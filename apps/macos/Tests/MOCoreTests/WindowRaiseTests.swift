// Wysunięcie zwykłego okna (`WindowRaise`): kroki dla każdego stanu aplikacji i okna, kroki przed alertem, przyczyna
// (jawny zamiar, gest, wygaśnięcie), kontrola po wysunięciu (drabina awaryjna), ponowienie po aktywacji, polityka
// aktywacji i linia dziennika. Czysta logika, bez okien.
import Foundation
import MOCore
import Testing

@Suite("Wysunięcie zwykłego okna")
struct WindowRaiseTests {
  private static let human: [WindowRaiseCause] = [.gesture, .launch, .command]

  /// Aplikacja nieaktywna, okno od człowieka: wymuszona aktywacja, bieżący pulpit, okno na wierzch, nad cudze okna
  /// i ponowienie po aktywacji.
  @Test func nieaktywnaOdCzlowieka() {
    for cause in Self.human {
      #expect(WindowRaise.steps(cause: cause, appActive: false, miniaturized: false, policyRegular: false)
              == [.regularPolicy, .forceActivate, .toActiveSpace, .keyAndFront, .frontRegardless, .retryOnActivation])
      #expect(WindowRaise.steps(cause: cause, appActive: false, miniaturized: false, policyRegular: true)
              == [.forceActivate, .toActiveSpace, .keyAndFront, .frontRegardless, .retryOnActivation])
    }
  }

  /// Bez człowieka (stoper, zdarzenie usługi): żadnej prośby o aktywację; okno widoczne nad cudzymi oknami
  /// i jedno podskoczenie w Docku.
  @Test func bezCzlowiekaBezAktywacji() {
    for regular in [false, true] {
      for mini in [false, true] {
        let s = WindowRaise.steps(cause: .programmatic, appActive: false, miniaturized: mini, policyRegular: regular)
        #expect(!s.contains(.forceActivate))
        #expect(!s.contains(.activate))
        #expect(!s.contains(.retryOnActivation))
        #expect(s.contains(.keyAndFront))
        #expect(s.contains(.frontRegardless))
        #expect(s.last == .attention)
      }
    }
    #expect(WindowRaise.steps(cause: .programmatic, appActive: false, miniaturized: false, policyRegular: true)
            == [.keyAndFront, .frontRegardless, .attention])
  }

  /// Aplikacja aktywna: zwykłe `makeKeyAndOrderFront` wystarcza, bez wysuwania nad cudze okna i bez ponowienia.
  @Test func aktywna() {
    for cause in WindowRaiseCause.allCases {
      #expect(WindowRaise.steps(cause: cause, appActive: true, miniaturized: false, policyRegular: true) == [.keyAndFront])
      // Przejście z `.accessory` także w aktywnej: druga aktywacja daje pasek menu.
      #expect(WindowRaise.steps(cause: cause, appActive: true, miniaturized: false, policyRegular: false)
              == [.regularPolicy, .activate, .keyAndFront])
    }
  }

  /// Okno w Docku wraca na ekran przed wysunięciem.
  @Test func zminimalizowane() {
    #expect(WindowRaise.steps(cause: .gesture, appActive: true, miniaturized: true, policyRegular: true)
            == [.deminiaturize, .keyAndFront])
    #expect(WindowRaise.steps(cause: .gesture, appActive: false, miniaturized: true, policyRegular: true)
            == [.forceActivate, .deminiaturize, .toActiveSpace, .keyAndFront, .frontRegardless, .retryOnActivation])
    #expect(WindowRaise.steps(cause: .programmatic, appActive: false, miniaturized: true, policyRegular: true)
            == [.deminiaturize, .keyAndFront, .frontRegardless, .attention])
  }

  /// Okno spoza polityki (panel wyboru folderu) nie zmienia polityki aktywacji.
  @Test func oknoSpozaPolityki() {
    #expect(WindowRaise.steps(cause: .gesture, appActive: false, miniaturized: false, policyRegular: false,
                              registered: false)
            == [.forceActivate, .toActiveSpace, .keyAndFront, .frontRegardless, .retryOnActivation])
    #expect(WindowRaise.steps(cause: .gesture, appActive: true, miniaturized: false, policyRegular: false,
                              registered: false) == [.keyAndFront])
  }

  /// Niezmienniki całej tabeli: wymuszona aktywacja tylko od człowieka w nieaktywnej aplikacji, podskoczenie tylko bez
  /// człowieka, dokładnie jedno `keyAndFront`, `orderFrontRegardless` po nim, aktywacje przed nim.
  @Test func niezmienniki() {
    for cause in WindowRaiseCause.allCases {
      for active in [false, true] {
        for mini in [false, true] {
          for regular in [false, true] {
            for registered in [false, true] {
              let s = WindowRaise.steps(cause: cause, appActive: active, miniaturized: mini, policyRegular: regular,
                                        registered: registered)
              #expect(s.filter { $0 == .keyAndFront }.count == 1)
              #expect(s.contains(.forceActivate) == (cause.human && !active))
              #expect(s.contains(.attention) == (!cause.human && !active))
              #expect(s.contains(.frontRegardless) == !active)
              #expect(!s.contains(.regularPolicy) || registered)
              let k = s.firstIndex(of: .keyAndFront)!
              if let f = s.firstIndex(of: .frontRegardless) { #expect(k < f) }
              if let a = s.firstIndex(of: .forceActivate) { #expect(a < k) }
              if let a = s.firstIndex(of: .activate) { #expect(a < k) }
              if let sp = s.firstIndex(of: .toActiveSpace) { #expect(sp < k) }
            }
          }
        }
      }
    }
  }

  /// Kroki przed alertem i panelem modalnym.
  @Test func krokiAlertu() {
    #expect(WindowRaise.modalSteps(cause: .gesture, appActive: false, policyRegular: false)
            == [.regularPolicy, .forceActivate, .toActiveSpace, .frontRegardless])
    #expect(WindowRaise.modalSteps(cause: .command, appActive: false, policyRegular: true)
            == [.forceActivate, .toActiveSpace, .frontRegardless])
    #expect(WindowRaise.modalSteps(cause: .programmatic, appActive: false, policyRegular: false)
            == [.regularPolicy, .toActiveSpace, .frontRegardless, .attention])
    for cause in WindowRaiseCause.allCases {
      #expect(WindowRaise.modalSteps(cause: cause, appActive: true, policyRegular: false) == [.toActiveSpace])
      #expect(WindowRaise.modalSteps(cause: cause, appActive: true, policyRegular: true) == [.toActiveSpace])
    }
  }

  /// Przyczyna: jawny zamiar wygrywa (także jawne tło nad świeżym wejściem); zamiar człowieka wygasa po
  /// `intentWindow`; bez zamiaru wejście albo bieżące zdarzenie w ostatnich sekundach = gest.
  @Test func przyczyna() {
    let now: TimeInterval = 1000
    func c(_ e: WindowRaiseIntent?, input: TimeInterval? = nil, src: WindowRaiseSource = .click,
           age: TimeInterval? = nil) -> WindowRaiseResolution {
      WindowRaise.cause(explicit: e, now: now, lastInput: input.map { WindowRaiseIntent(cause: .gesture, source: src, at: now - $0) },
                        eventAge: age)
    }
    #expect(c(WindowRaiseIntent(cause: .launch, source: .launch, at: now)) == .init(cause: .launch, source: .launch))
    #expect(c(WindowRaiseIntent(cause: .command, source: .terminal, at: now - 20), input: 999)
            == .init(cause: .command, source: .terminal))
    // Jawne tło bije świeże wejście.
    #expect(c(WindowRaiseIntent(cause: .programmatic, source: .timer, at: now), input: 0, age: 0)
            == .init(cause: .programmatic, source: .timer))
    // Zamiar niesiony 20 s nadal gestem; po `intentWindow` wygasa.
    #expect(c(WindowRaiseIntent(cause: .gesture, source: .menu, at: now - 20)) == .init(cause: .gesture, source: .menu))
    #expect(c(WindowRaiseIntent(cause: .gesture, source: .menu, at: now - WindowRaise.intentWindow - 1))
            == .init(cause: .programmatic, source: .menu, expired: true))
    // Bez zamiaru.
    #expect(c(nil) == .init(cause: .programmatic, source: .unknown))
    #expect(c(nil, input: 0, src: .menu) == .init(cause: .gesture, source: .menu))
    #expect(c(nil, input: WindowRaise.gestureWindow, src: .key) == .init(cause: .gesture, source: .key))
    #expect(c(nil, input: WindowRaise.gestureWindow + 0.1) == .init(cause: .programmatic, source: .unknown))
    #expect(c(nil, input: -1) == .init(cause: .programmatic, source: .unknown))
    // Bieżące zdarzenie (akcja menu: wybór pozycji niewidoczny dla monitora) też jest gestem.
    #expect(c(nil, input: 60, age: 0.2) == .init(cause: .gesture, source: .click))
    #expect(c(nil, age: WindowRaise.gestureWindow + 1) == .init(cause: .programmatic, source: .unknown))
  }

  /// Kontrola po wysunięciu: drabina `reactivate` → `attention` tylko od człowieka i tylko przy nieaktywnej aplikacji.
  @Test func drabina() {
    func f(_ cause: WindowRaiseCause = .gesture, attempt: Int = 0, visible: Bool = true, active: Bool,
           key: Bool = false, anyKey: Bool = false) -> WindowRaiseFollowUp {
      WindowRaise.followUp(cause: cause, attempt: attempt, visible: visible, appActive: active, isKey: key,
                           appHasKeyWindow: anyKey)
    }
    #expect(f(active: true, key: true, anyKey: true) == .none)
    #expect(f(active: true) == .rekey)
    #expect(f(active: true, anyKey: true) == .none)             // klawiaturę ma inne nasze okno: wybór człowieka
    #expect(f(active: false) == .reactivate)
    #expect(f(attempt: 1, active: false) == .attention)
    #expect(f(attempt: 2, active: false) == .none)
    #expect(f(visible: false, active: false) == .none)
    #expect(f(.programmatic, active: false) == .none)
    #expect(f(.programmatic, active: true) == .none)
    #expect(f(.command, active: false) == .reactivate)
  }

  /// Ponowienie po aktywacji: raz, krótko po wysunięciu, tylko okno na ekranie i bez klawiatury.
  @Test func ponowienie() {
    #expect(WindowRaise.retry(elapsed: 0.5, visible: true, miniaturized: false, isKey: false))
    #expect(!WindowRaise.retry(elapsed: 0.5, visible: true, miniaturized: false, isKey: true))
    #expect(!WindowRaise.retry(elapsed: 0.5, visible: false, miniaturized: false, isKey: false))
    #expect(!WindowRaise.retry(elapsed: 0.5, visible: true, miniaturized: true, isKey: false))
    #expect(!WindowRaise.retry(elapsed: WindowRaise.retryWindow + 0.1, visible: true, miniaturized: false, isKey: false))
    #expect(!WindowRaise.retry(elapsed: -1, visible: true, miniaturized: false, isKey: false))
  }

  @Test func polityka() {
    #expect(!WindowRaise.regular(openWindows: 0))
    #expect(WindowRaise.regular(openWindows: 1))
    #expect(WindowRaise.regular(openWindows: 3))
  }

  /// Linia dziennika: stałe pola w stałej kolejności, wartości bez spacji, bez treści.
  @Test func liniaDziennika() {
    var e = WindowRaiseLog.Entry(what: "settings", resolution: .init(cause: .command, source: .terminal),
                                 steps: [.regularPolicy, .forceActivate, .keyAndFront], activeBefore: false, frontBefore: .other)
    e.activeAfter = true; e.keyAfter = true; e.onSpace = true; e.visible = true; e.ms = 512
    #expect(WindowRaiseLog.line(e) == "lifecycle.window raise what=settings cause=command src=terminal "
            + "steps=regularPolicy,forceActivate,keyAndFront before=inactive/other after=active,key,space follow=none ms=512")
    var g = WindowRaiseLog.Entry(what: "quit Busy", resolution: .init(cause: .programmatic, source: .menu, expired: true),
                                 steps: [], activeBefore: true, frontBefore: .own)
    g.followUps = [.reactivate, .attention]
    let l = WindowRaiseLog.line(g)
    #expect(l == "lifecycle.window raise what=quit-Busy cause=programmatic expired src=menu steps=none before=active/self "
            + "after=hidden follow=reactivate,attention ms=0")
    let fields = l.split(separator: " ").dropFirst(2)
    #expect(fields.filter { !$0.contains("=") } == ["expired"])
  }
}
