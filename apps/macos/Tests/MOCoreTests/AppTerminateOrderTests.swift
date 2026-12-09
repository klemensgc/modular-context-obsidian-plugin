// Kolejność zamykania aplikacji (D3 v2 §3.1, K0-03c, K0-35c; WP2-wpiecie). `AppDelegate` jest w celu wykonywalnym
// (AppKit), a cel testów zależy tylko od `MOCore`, więc tej logiki nie da się wywołać — test czyta źródło
// (`#filePath`, jak `LocalizableStringsTests`) i pilnuje kontraktu dla kolejnych pisarzy pliku (kolejka WP2.md:
// … → 25 → 16 → 21a → 21b → 27 → 22):
//   · `stopModule` czeka na `DisplayCoordinator.stop(deadlineMs:completion:)` i dopiero w jego completion zwalnia
//     dotyk (`IOHIDManagerClose`) i woła własne `completion`;
//   · `beginStop` woła `HostLink.shared.close()` i `sup.stop` dopiero w completion `stopModule` (host przed demonem),
//     a `replyTerminate()` w completion `sup.stop`;
//   · `applicationShouldTerminate` nigdy nie odpowiada `.terminateNow`; gałąź bez nadzorcy odpowiada w completion
//     `stopModule` i zwraca `.terminateLater`.
// Komentarze i treść literałów tekstowych są przed analizą zamaskowane (nawiasy klamrowe w nich się nie liczą).
import Foundation
import Testing

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/AppTerminateOrderTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Źródło z komentarzami i treścią literałów zamienionymi na spacje (te same pozycje; interpolacja `\(…)` zostaje
/// kodem). Bez literałów wieloliniowych i surowych (`AppDelegate` ich nie ma — sprawdza to test).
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

/// Tekst bez pierwszego wystąpienia `fragment` (do sprawdzeń „poza blokiem”).
private func bez(_ fragment: String, w tekst: String) -> String {
  guard let r = tekst.range(of: fragment) else { return tekst }
  return tekst.replacingCharacters(in: r, with: "")
}

private func zrodloAppDelegate() throws -> String {
  let plik = ekranik.appendingPathComponent("Sources/moduleONE/App/AppDelegate.swift")
  let src = try String(contentsOf: plik, encoding: .utf8)
  #expect(!src.contains("\"\"\""), "literał wieloliniowy — maskowanie go nie obsługuje")
  #expect(!src.contains("#\""), "literał surowy — maskowanie go nie obsługuje")
  return zamaskowane(src)
}

@Suite struct AppTerminateOrderTests {
  @Test func maskowanieUkrywaKomentarzeITresciTekstow() {
    let m = zamaskowane("a { \"x { \\(f(\"}\")) }\" } // { b\n/* } */ c")
    #expect(m.filter { $0 == "{" }.count == 1)
    #expect(m.filter { $0 == "}" }.count == 1)
    #expect(m.contains("f("))                                  // interpolacja zostaje kodem
    #expect(m.contains("c"))
    #expect(!m.contains("b"))
  }

  @Test func stopModuleCzekaNaKoordynatora() throws {
    let src = try zrodloAppDelegate()
    let cialo = try #require(blok(po: "private func stopModule(completion:", w: src))
    #expect(!cialo.contains("DisplayCoordinator.shared.stop {"))
    #expect(!cialo.contains("DisplayCoordinator.shared.stop()"))
    #expect(!cialo.contains("DisplayCoordinator.shared.stop(completion"))
    let poStopie = try #require(blok(po: "DisplayCoordinator.shared.stop(deadlineMs:", w: cialo))
    #expect(poStopie.contains("IOHIDManagerClose"))           // dotyk po zwolnieniu obrazu (D3 §3.1)
    #expect(poStopie.contains("completion()"))
    let poza = bez(poStopie, w: cialo)
    #expect(!poza.contains("IOHIDManagerClose"))
    #expect(!poza.contains("completion()"))
  }

  @Test func beginStopHostIDemonDopieroPoKoordynatorze() throws {
    let src = try zrodloAppDelegate()
    let cialo = try #require(blok(po: "private func beginStop(", w: src))
    #expect(!cialo.contains("stopModule()"))
    let poModule = try #require(blok(po: "stopModule {", w: cialo))
    let host = try #require(poModule.range(of: "HostLink.shared.close()"))
    let demon = try #require(poModule.range(of: "sup.stop"))
    #expect(host.lowerBound < demon.lowerBound)              // host przed demonem (D3 §3.1)
    let poDemonie = try #require(blok(po: "sup.stop", w: poModule))
    #expect(poDemonie.contains("replyTerminate()"))
    let poza = bez(poModule, w: cialo)
    #expect(!poza.contains("HostLink.shared.close()"))
    #expect(!poza.contains("sup.stop"))
  }

  /// Zamykanie nie czeka na pęk kluczy: Multiplayer dostaje `close()` od razu (bez czekania na wiszący odczyt), zanim
  /// ruszy zatrzymanie modułu i demona, a w ciele `applicationShouldTerminate` nic nie czyta sejfu Multiplayera.
  @Test func beginStopZamykaMultiplayeraBezCzekaniaNaPek() throws {
    let src = try zrodloAppDelegate()
    let cialo = try #require(blok(po: "private func beginStop(", w: src))
    let close = try #require(cialo.range(of: "MultiplayerWiring.shared.close()"))
    let modul = try #require(cialo.range(of: "stopModule {"))
    #expect(close.lowerBound < modul.lowerBound)
    let pytanie = try #require(blok(po: "func applicationShouldTerminate(", w: src))
    for odczyt in ["vault.load", "refresh()", "tryAgain()", "helloSent()"] {
      #expect(!pytanie.contains(odczyt) && !cialo.contains(odczyt), "zamykanie dotyka sejfu Multiplayera: \(odczyt)")
    }
  }

  @Test func applicationShouldTerminateBezTerminateNow() throws {
    let src = try zrodloAppDelegate()
    let cialo = try #require(blok(po: "func applicationShouldTerminate(", w: src))
    #expect(!cialo.contains(".terminateNow"))
    let bezNadzorcy = try #require(blok(po: "guard let sup = supervisor else", w: cialo))
    #expect(bezNadzorcy.contains("return .terminateLater"))
    let poModule = try #require(blok(po: "stopModule {", w: bezNadzorcy))
    #expect(poModule.contains("replyTerminate()"))
    #expect(!bez(poModule, w: bezNadzorcy).contains("replyTerminate()"))
  }
}
