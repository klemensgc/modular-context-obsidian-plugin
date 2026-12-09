// Wpięcia powierzchni modułu przy DirectUSB i zrzutu ekranu (K0-31d, K0-21c, K0-40g, K0-40h; WP2-wpiecie-2).
//   · Reguła (MOCore, wykonywana): moduł jest widzem przy DirectUSB tak samo jak przy Compat — `ready` zależy od
//     `boardShown`, a nie od rodzaju transportu: okno offscreen jest (`boardShown = true`) → `ready` możliwe, okna nie
//     ma → `ready:false`; Compat bez zmian.
//   · Strażniki źródła (cel testów linkuje tylko `MOCore`, a `ViewerLease`, `BoardBridge`, `DisplayCoordinator`
//     i `AppDelegate` są w celu aplikacji — wzór `AppTerminateOrderTests`): `ViewerLease.update` bierze `boardShown`
//     z `DisplayCoordinator.shared.moduleBoardShown` (nie z widoczności panelu Compat); `moduleBoardShown` ma gałąź
//     DirectUSB = okno offscreen istnieje, poza kalibracją; `BoardBridge.webView(.module)` daje okno offscreen, gdy ono
//     istnieje, przy DirectUSB bez niego — nic, inaczej panel Compat; okno offscreen jest pod `Touch.board` dokładnie
//     na czas życia toru DirectUSB; `ScreenShot.install()` raz, w kroku 9 po starcie lease widza i mostu; `dobij()`
//     w `HostLinkClientTests` zabija wyłącznie proces `sleep` (K0-40g).
// Komentarze i treść literałów są przed analizą zamaskowane (kopia pomocników z `AppTerminateOrderTests`, tam
// prywatnych).
import Foundation
import MOCore
import Testing

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/ModuleSurfaceWiringTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private let ekranOk = ViewerScreenState()

private func modul(_ owner: DisplayTransportKind?, _ state: DisplayLinkState = .streaming, shown: Bool,
                   touch: Double = 1e12, seen: Bool = false) -> ModuleViewerInput {
  ModuleViewerInput(owner: owner, state: state, boardShown: shown, msSinceTouch: touch, confirmedSeen: seen)
}

/// Źródło z komentarzami i treścią literałów zamienionymi na spacje (te same pozycje; interpolacja `\(…)` zostaje
/// kodem). Bez literałów wieloliniowych i surowych (sprawdza `zrodlo`).
private func zamaskowane(_ src: String) -> String {
  let c = Array(src.unicodeScalars)
  var out = c
  var i = 0
  var stos: [Int] = []          // dla każdej otwartej interpolacji: głębokość nawiasów okrągłych
  var wTekscie = false
  func spacja(_ k: Int) { if out[k] != "\n" { out[k] = " " } }
  while i < c.count {
    if wTekscie {
      if c[i] == "\\", i + 1 < c.count {
        if c[i + 1] == "(" { stos.append(0); wTekscie = false; i += 2; continue }
        spacja(i); spacja(i + 1); i += 2; continue
      }
      if c[i] == "\"" { wTekscie = false; i += 1; continue }
      spacja(i); i += 1; continue
    }
    if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
      while i < c.count, c[i] != "\n" { spacja(i); i += 1 }
      continue
    }
    if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
      while i < c.count, !(c[i] == "*" && i + 1 < c.count && c[i + 1] == "/") { spacja(i); i += 1 }
      if i < c.count { spacja(i); spacja(i + 1); i += 2 }
      continue
    }
    if c[i] == "\"" { wTekscie = true; i += 1; continue }
    if !stos.isEmpty {
      if c[i] == "(" { stos[stos.count - 1] += 1 }
      if c[i] == ")" {
        if stos[stos.count - 1] == 0 { stos.removeLast(); wTekscie = true; i += 1; continue }
        stos[stos.count - 1] -= 1
      }
    }
    i += 1
  }
  var s = ""
  s.unicodeScalars.append(contentsOf: out)
  return s
}

/// Blok `{ … }` od pierwszego `{` w `znacznik` albo za nim (bez nawiasów); nil, gdy brak znacznika lub bloku.
private func blok(po znacznik: String, w tekst: String) -> String? {
  guard let r = tekst.range(of: znacznik), let otw = tekst[r.lowerBound...].firstIndex(of: "{") else { return nil }
  var glebokosc = 0
  var i = otw
  while i < tekst.endIndex {
    if tekst[i] == "{" { glebokosc += 1 }
    if tekst[i] == "}" {
      glebokosc -= 1
      if glebokosc == 0 { return String(tekst[tekst.index(after: otw)..<i]) }
    }
    i = tekst.index(after: i)
  }
  return nil
}

/// Liczba wystąpień `fragment` w `tekst`.
private func ile(_ fragment: String, w tekst: String) -> Int { tekst.components(separatedBy: fragment).count - 1 }

/// `a` występuje w `tekst` przed `b` (oba muszą być).
private func przed(_ a: String, _ b: String, w tekst: String) -> Bool {
  guard let ra = tekst.range(of: a), let rb = tekst.range(of: b) else { return false }
  return ra.lowerBound < rb.lowerBound
}

private func zrodlo(_ sciezka: String) throws -> String {
  let src = try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
  #expect(!src.contains("\"\"\""), "\(sciezka): literał wieloliniowy — maskowanie go nie obsługuje")
  #expect(!src.contains("#\""), "\(sciezka): literał surowy — maskowanie go nie obsługuje")
  return zamaskowane(src)
}

@Suite struct ModuleSurfaceWiringTests {
  // MARK: reguła (MOCore) — K0-31d

  @Test func directZOknemOffscreenModulMozeBycWidzem() {
    #expect(ViewerLeaseRule.moduleReady(modul(.directUSB, shown: true, touch: 0), screen: ekranOk))
    #expect(ViewerLeaseRule.moduleReady(modul(.directUSB, shown: true, seen: true), screen: ekranOk))   // „Widzę tablicę”
    #expect(!ViewerLeaseRule.moduleReady(modul(.directUSB, shown: true), screen: ekranOk))              // bez dowodu obrazu
    #expect(!ViewerLeaseRule.moduleReady(modul(.directUSB, shown: true, touch: 0), screen: ViewerScreenState(locked: true)))
  }

  @Test func directBezOknaOffscreenToReadyFalse() {
    for (touch, seen) in [(0.0, false), (1e12, true), (0.0, true)] {
      #expect(!ViewerLeaseRule.moduleReady(modul(.directUSB, shown: false, touch: touch, seen: seen), screen: ekranOk))
    }
  }

  @Test func compatBezZmian() {
    #expect(ViewerLeaseRule.moduleReady(modul(.usbDisplayCompat, shown: true, touch: 0), screen: ekranOk))
    #expect(ViewerLeaseRule.moduleReady(modul(.usbDisplayCompat, shown: true, seen: true), screen: ekranOk))
    #expect(!ViewerLeaseRule.moduleReady(modul(.usbDisplayCompat, shown: false, touch: 0, seen: true), screen: ekranOk))  // Pulpit, kalibracja
    #expect(!ViewerLeaseRule.moduleReady(modul(.usbDisplayCompat, shown: true), screen: ekranOk))
  }

  /// Ta sama tablica wejść daje to samo `ready` przy obu transportach: o widzu decyduje `boardShown`, nie backend.
  @Test func regulaNieRozrozniaTransportu() {
    let stany: [DisplayLinkState] = [.absent, .detected, .busy(owner: "UsbDisplay"), .claimed, .authenticated, .streaming,
                                     .recovering(attempt: 1), .fault(.timeout(stage: "bulk"))]
    for s in stany {
      for shown in [true, false] {
        for (touch, seen) in [(0.0, false), (1e12, true), (1e12, false), (-1.0, false)] {
          for ekran in [ekranOk, ViewerScreenState(locked: true), ViewerScreenState(asleep: true)] {
            let d = ViewerLeaseRule.moduleReady(modul(.directUSB, s, shown: shown, touch: touch, seen: seen), screen: ekran)
            let c = ViewerLeaseRule.moduleReady(modul(.usbDisplayCompat, s, shown: shown, touch: touch, seen: seen), screen: ekran)
            #expect(d == c, "\(s) shown=\(shown) touch=\(touch) seen=\(seen) ekran=\(ekran)")
          }
        }
      }
    }
  }

  // MARK: strażniki źródła — ViewerLease (K0-31d)

  @Test func viewerLeaseBierzeBoardShownZKoordynatora() throws {
    let src = try zrodlo("Sources/moduleONE/Board/ViewerLease.swift")
    let update = try #require(blok(po: "func update()", w: src))
    #expect(update.contains("boardShown: DisplayCoordinator.shared.moduleBoardShown"))
    #expect(ile("boardShown:", w: update) == 1)
    // Widoczność panelu Compat i kalibrację liczy wyłącznie koordynator (jedno źródło dla obu backendów).
    #expect(!src.contains("panel.isVisible"))
    #expect(!src.contains("calibrating"))
    #expect(!update.contains("ModuleBoardController"))
  }

  /// Kontrakt `DisplayCoordinator.moduleBoardShown` (plik WP2-20, tu tylko czytany), na którym opiera się lease.
  @Test func moduleBoardShownDirectToOknoOffscreen() throws {
    let src = try zrodlo("Sources/moduleONE/Display/DisplayCoordinator.swift")
    let cialo = try #require(blok(po: "var moduleBoardShown: Bool", w: src))
    let kalibracja = "guard !ModuleBoardController.shared.calibrating else { return false }"
    let direct = "if runner.policy.active == .directUSB { return directSource != nil }"
    let compat = "return ModuleBoardController.shared.board?.panel.isVisible == true"
    #expect(przed(kalibracja, direct, w: cialo))
    #expect(przed(direct, compat, w: cialo))
    #expect(ile("return", w: cialo) == 3)
  }

  // MARK: strażniki źródła — BoardBridge.webView(.module) (K0-21c)

  @Test func webViewModuluOknoOffscreenPrzyDirect() throws {
    let src = try zrodlo("Sources/moduleONE/Board/NativeBridge.swift")
    let cialo = try #require(blok(po: "func webView(_ surface: BoardSurface) -> WKWebView?", w: src))
    let mod = try #require(cialo.range(of: "case .module:"))
    let okno = try #require(cialo.range(of: "case .window:"))
    #expect(mod.lowerBound < okno.lowerBound)
    let modul = String(cialo[mod.upperBound..<okno.lowerBound])
    let offscreen = "if let offscreen = Touch.board as? OffscreenBoard { return offscreen.web }"
    let bezOkna = "guard DisplayCoordinator.shared.activeKind != .directUSB else { return nil }"
    let panel = "return ModuleBoardController.shared.board?.web"
    #expect(przed(offscreen, bezOkna, w: modul))
    #expect(przed(bezOkna, panel, w: modul))
    #expect(ile("return", w: modul) == 3)
    #expect(ile("ModuleBoardController.shared.board?.web", w: src) == 1)   // jedno miejsce wyboru widoku modułu
  }

  /// `Touch.board` wskazuje okno offscreen dokładnie na czas życia toru DirectUSB (`directSource`) — na tym opiera się
  /// wybór widoku modułu w moście (plik WP2-20, tu tylko czytany).
  @Test func oknoOffscreenPodTouchBoardNaCzasToruDirect() throws {
    let src = try zrodlo("Sources/moduleONE/Display/DisplayCoordinator.swift")
    let ensure = try #require(blok(po: "private func ensureDirectSource()", w: src))
    #expect(przed("directSource = src", "Touch.board = src.board", w: ensure))
    let tear = try #require(blok(po: "private func tearDownDirect()", w: src))
    #expect(przed("directSource = nil", "if let b = Touch.board, b === src.board { Touch.board = ModuleBoardController.shared.board }", w: tear))
    #expect(ile("Touch.board =", w: src) == 2)
    #expect(ile("directSource = ", w: src) == 2)                           // przypisania tylko w tych dwóch miejscach
  }

  // MARK: strażnik źródła — ScreenShot.install() (K0-21c)

  @Test func zrzutWpietyRazPoMoscieWKroku9() throws {
    let src = try zrodlo("Sources/moduleONE/App/AppDelegate.swift")
    #expect(ile("ScreenShot.install()", w: src) == 1)
    #expect(ile("ScreenShot", w: src) == 1)                               // bez innych odwołań (np. `shooter =` wprost)
    let krok9 = try #require(blok(po: "private func startModule()", w: src))
    #expect(krok9.contains("ScreenShot.install()"))
    #expect(przed("ViewerLease.shared.start(port:", "ScreenShot.install()", w: krok9))
    #expect(przed("BoardBridge.shared.start()", "ScreenShot.install()", w: krok9))
    #expect(!src.contains("BoardBridge.shared.shooter"))
  }

  // MARK: strażnik źródła — sprzątanie atrap w testach (K0-40g)

  /// `dobij()` w `HostLinkClientTests` zabija wyłącznie proces `sleep` — nigdy powłoki (recykling pidu: powłoką bywa
  /// terminal właściciela). Źródło surowe: plik ma literały wieloliniowe (atrapa), a treść literału jest tu istotna;
  /// ciało `dobij()` nie ma komentarzy.
  @Test func dobijTylkoProcesSleep() throws {
    let src = try String(contentsOf: ekranik.appendingPathComponent("Tests/MOCoreTests/HostLinkClientTests.swift"), encoding: .utf8)
    #expect(ile("private func dobij(", w: src) == 1)
    let cialo = try #require(blok(po: "private func dobij(_ pid: Int32?)", w: src))
    #expect(cialo.contains("guard let pid, pidAlive(pid), procName(pid) == \"sleep\" else { return }"))
    #expect(ile("kill(", w: cialo) == 1)
    #expect(ile("procName(", w: cialo) == 1)
    #expect(!cialo.contains("//"))
    for powloka in ["\"sh\"", "\"bash\"", "\"dash\"", "\"zsh\""] { #expect(!cialo.contains(powloka), "\(powloka) w dobij()") }
  }
}
