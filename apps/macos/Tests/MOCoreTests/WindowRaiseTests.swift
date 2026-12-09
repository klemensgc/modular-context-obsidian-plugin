// Wysunięcie zwykłego okna (`WindowRaise`): kroki dla każdego stanu aplikacji i okna, przyczyna (gest, start, bez
// gestu), ponowienie po aktywacji i polityka aktywacji. Czysta logika, bez okien.
import Foundation
import MOCore
import Testing

@Suite("Wysunięcie zwykłego okna")
struct WindowRaiseTests {
  /// Aplikacja nieaktywna, okno z gestu: aktywacja, okno na wierzch, nad cudze okna i ponowienie po aktywacji.
  @Test func nieaktywnaZGestu() {
    #expect(WindowRaise.steps(cause: .gesture, appActive: false, miniaturized: false, policyRegular: false)
            == [.regularPolicy, .activate, .keyAndFront, .frontRegardless, .retryOnActivation])
    #expect(WindowRaise.steps(cause: .gesture, appActive: false, miniaturized: false, policyRegular: true)
            == [.activate, .keyAndFront, .frontRegardless, .retryOnActivation])
  }

  /// Okno startowe zachowuje się jak okno z gestu.
  @Test func oknoStartowe() {
    #expect(WindowRaise.steps(cause: .launch, appActive: false, miniaturized: false, policyRegular: false)
            == [.regularPolicy, .activate, .keyAndFront, .frontRegardless, .retryOnActivation])
  }

  /// Bez gestu (polecenie z terminala, zdarzenie w tle): tylko kooperatywna aktywacja, okno nie wychodzi nad cudze okna.
  @Test func bezGestuNieWychodziNadCudzeOkna() {
    for regular in [false, true] {
      for mini in [false, true] {
        let s = WindowRaise.steps(cause: .programmatic, appActive: false, miniaturized: mini, policyRegular: regular)
        #expect(!s.contains(.frontRegardless))
        #expect(!s.contains(.retryOnActivation))
        #expect(s.contains(.keyAndFront))
        #expect(s.contains(.activate))
      }
    }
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
            == [.activate, .deminiaturize, .keyAndFront, .frontRegardless, .retryOnActivation])
  }

  /// Okno spoza polityki (panel wyboru folderu) nie zmienia polityki aktywacji.
  @Test func oknoSpozaPolityki() {
    #expect(WindowRaise.steps(cause: .gesture, appActive: false, miniaturized: false, policyRegular: false,
                              registered: false) == [.activate, .keyAndFront, .frontRegardless, .retryOnActivation])
    #expect(WindowRaise.steps(cause: .gesture, appActive: true, miniaturized: false, policyRegular: false,
                              registered: false) == [.keyAndFront])
  }

  /// `orderFrontRegardless` stoi zawsze po `makeKeyAndOrderFront` (najpierw porządek wśród okien aplikacji).
  @Test func kolejnosc() {
    for cause in WindowRaiseCause.allCases {
      for active in [false, true] {
        for mini in [false, true] {
          for regular in [false, true] {
            let s = WindowRaise.steps(cause: cause, appActive: active, miniaturized: mini, policyRegular: regular)
            #expect(s.filter { $0 == .keyAndFront }.count == 1)
            if let f = s.firstIndex(of: .frontRegardless), let k = s.firstIndex(of: .keyAndFront) { #expect(k < f) }
            if let a = s.firstIndex(of: .activate), let k = s.firstIndex(of: .keyAndFront) { #expect(a < k) }
          }
        }
      }
    }
  }

  /// Przyczyna: jawna wygrywa; inaczej zdarzenie wejścia w ostatnich sekundach = gest; brak albo dawno = bez gestu.
  @Test func przyczyna() {
    #expect(WindowRaise.cause(explicit: .launch, sinceInput: nil) == .launch)
    #expect(WindowRaise.cause(explicit: .gesture, sinceInput: 999) == .gesture)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: nil) == .programmatic)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: 0) == .gesture)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: WindowRaise.gestureWindow) == .gesture)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: WindowRaise.gestureWindow + 0.1) == .programmatic)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: 60) == .programmatic)
    #expect(WindowRaise.cause(explicit: nil, sinceInput: -1) == .programmatic)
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
}
