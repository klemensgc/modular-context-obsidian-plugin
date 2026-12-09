// Klawiatura Maca dla pól tekstowych tablicy na module (WP2-04, przeniesione z klasy `Board` w main.swift; WP2-08:
// decyzja K0-29a). Wiadomość `{kb}` z `keyboardJS` przyjmuje most (Board/NativeBridge.swift, warunki w
// MOCore/Bridge/BridgeMessage.swift: tylko moduł, główna ramka i pochodzenie tablicy, tuż po dotyku modułu, tylko
// Compat — przy DirectUSB moduł nie ma klawiatury) i woła `ModuleBoard.bridgeKeyboard` → `takeKeyboard` /
// `releaseKeyboard`. Pola `#task` i edytora rutyn są na module tylko do odczytu po stronie strony (WP1, K0-29a);
// pozostałe pola zachowują klawiaturę Maca jak na `moduleone/v1`. Powrót klawiatury (K0-30, D3 §3.8): gdy przed
// stuknięciem kluczowe było własne okno moduleONE (np. okno tablicy na Macu), klawiatura wraca do tego okna, a nie do
// obcej aplikacji z wcześniejszego razu. Stan (previousApp, previousOwnWindow, releaseWork, releasing, kbGen,
// keyDrop) zostaje polami ModuleBoard. Menu Edycja (⌘C/⌘V/… w polu WKWebView) daje App/MainMenu.swift (K0-09).
import Cocoa
import WebKit
import MOCore

extension ModuleBoard {
  // MARK: klawiatura dla pól tekstowych
  /// Panel jest nieaktywujący: staje się kluczowym (dostaje klawisze) bez aktywowania Ekranika — menu,
  /// okna i aplikacja z przodu na głównym ekranie zostają, jak były.
  func takeKeyboard() {
    releaseWork?.cancel(); releaseWork = nil
    if panel.isKeyWindow || !panel.isVisible { return }
    if let fa = NSWorkspace.shared.frontmostApplication {
      if fa.processIdentifier != getpid() {
        previousApp = fa; previousOwnWindow = nil
      } else if let w = NSApp.keyWindow, w !== panel, w !== keyDrop, WindowPlacement.eligible(w) {
        previousOwnWindow = w; previousApp = nil          // K0-30: `previousApp` = własne okno, gdy było kluczowe
      }
    }
    kbGen += 1; releasing = false
    Panel.allowKey = true
    panel.makeKey()
    panel.makeFirstResponder(web)
    if !panel.isKeyWindow {
      Panel.allowKey = false      // inaczej panel mógłby później wziąć klucz sam (bez stuknięcia), np. gdy aplikacja z przodu zamknie okno
      log("klawiatura: panel nie przyjął klucza (pole na module bez klawiatury)")
    }
  }
  /// Oddanie z opóźnieniem: szybkie wyjście i wejście w pole (przeskok między polami) nie miga klawiaturą.
  func releaseKeyboard(after delay: Double) {
    releaseWork?.cancel()
    let w = DispatchWorkItem { [weak self] in self?.giveKeyboardBack() }
    releaseWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
  }
  func giveKeyboardBack() {
    releaseWork = nil
    Panel.allowKey = false
    guard panel.isKeyWindow else { return }
    releasing = true
    // Sprawdzone na sprzęcie: activate() aplikacji, która i tak jest „z przodu” (nieaktywujący panel jej
    // nie zmienia), klucza NIE oddaje. Oddaje go zniknięcie naszego okna z kluczem — więc klucz bierze na
    // mgnienie niewidoczny KeyDrop i od razu znika.
    keyDrop.setFrameOrigin(panel.frame.origin)
    keyDrop.stageFrontRegardless(); keyDrop.makeKey(); keyDrop.orderOut(nil)
    // Własne okno moduleONE było kluczowe przed stuknięciem → klawiatura wraca do niego (K0-30). Inaczej: gdy z przodu
    // stoi już coś innego niż zapamiętana aplikacja — wracamy do zapamiętanej.
    if let w = previousOwnWindow, w.isVisible, !w.isMiniaturized {
      w.stageKeyAndFront()
    } else if let p = previousApp, !p.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier != p.processIdentifier {
      p.activate(options: [])
    }
    let gen = kbGen
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self, self.kbGen == gen else { return }      // w międzyczasie pole znów wzięło klawiaturę
      if self.panel.isKeyWindow {
        // Zabezpieczenie (nie powinno się zdarzyć): zdjęcie i wstawienie tablicy też oddaje klucz.
        log("klawiatura: KeyDrop nie oddał klucza — przekładam tablicę")
        self.panel.orderOut(nil)
        self.panel.stageFrontRegardless()
      }
      self.releasing = false
    }
  }
}
