// Teksty interfejsu natywnego (D3 v2 §5.4; WP2-07): `Resources/pl.lproj/Localizable.strings` ma dokładnie klucze
// z wywołań `L10n.t("klucz", "tekst")` w `Sources/moduleONE` (poza komentarzami), z tymi samymi znacznikami formatu
// (tekst w kodzie = angielskie źródło, plik = tłumaczenie polskie, od 16.11.2026); plik jest
// poprawnym plikiem `.strings` (UTF-8), tekst zapasowy w kodzie nie ma interpolacji `\(…)` (teksty przechodzą
// przez `String(format:)`), a ten sam klucz ma wszędzie ten sam tekst. Kod aplikacji jest w celu wykonywalnym, więc
// test czyta pliki z repo (`#filePath`), jak `CalibrationTests`.
import Foundation
import MOCore
import Testing

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/LocalizableStringsTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// `L10n.t("klucz", "tekst")` z literałami w jednej linii.
private let wywolanie = try! NSRegularExpression(pattern: #"L10n\.t\("([^"\\]+)", "((?:[^"\\]|\\.)*)"\)"#)

private struct Uzycie { let klucz: String; let tekst: String; let miejsce: String }

/// Literał Swifta → tekst (tylko ucieczki dopuszczalne w tekstach interfejsu).
private func odUcieczki(_ s: String) -> String? {
  var out = "", it = s.makeIterator()
  while let c = it.next() {
    guard c == "\\" else { out.append(c); continue }
    switch it.next() {
    case "n": out.append("\n")
    case "t": out.append("\t")
    case "\"": out.append("\"")
    case "\\": out.append("\\")
    default: return nil                                       // \( … ) albo inna ucieczka
    }
  }
  return out
}

private func uzycia() throws -> [Uzycie] {
  let src = ekranik.appendingPathComponent("Sources/moduleONE")
  var out: [Uzycie] = []
  let pliki = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?
    .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path } ?? []
  for plik in pliki {
    let tresc = try String(contentsOf: plik, encoding: .utf8)
    for (n, linia) in tresc.components(separatedBy: "\n").enumerated() {
      if linia.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
      let ns = linia as NSString
      for m in wywolanie.matches(in: linia, range: NSRange(location: 0, length: ns.length)) {
        let miejsce = "\(plik.lastPathComponent):\(n + 1)"
        let surowy = ns.substring(with: m.range(at: 2))
        guard let tekst = odUcieczki(surowy) else { Issue.record("niedozwolona ucieczka w \(miejsce): \(surowy)"); continue }
        out.append(Uzycie(klucz: ns.substring(with: m.range(at: 1)), tekst: tekst, miejsce: miejsce))
      }
    }
  }
  return out
}

/// Znaczniki formatu `String(format:)` po kolei (`%@`, `%ld`, `%08x`…; `%%` pomijany).
private func znaczniki(_ s: String) -> [String] {
  let rx = try! NSRegularExpression(pattern: #"%(?!%)[0-9.]*(?:l{0,2})[@dxXuf]"#)
  let ns = s.replacingOccurrences(of: "%%", with: "") as NSString
  return rx.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
}

private func plikStrings() throws -> [String: String] {
  let data = try Data(contentsOf: ekranik.appendingPathComponent("Resources/pl.lproj/Localizable.strings"))
  let p = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
  return try #require(p as? [String: String])
}

@Suite struct LocalizableStringsTests {
  @Test func kluczeITekstyZgodneZKodem() throws {
    let u = try uzycia()
    let plik = try plikStrings()
    #expect(u.count >= 40)                                      // menu, pasek stanu, „Przenieś”, zamknięcie, O programie
    var zKodu: [String: String] = [:]
    for x in u {
      if let inny = zKodu[x.klucz], inny != x.tekst { Issue.record("klucz \(x.klucz) ma dwa teksty (\(x.miejsce))") }
      zKodu[x.klucz] = x.tekst
      #expect(plik[x.klucz] != nil, "\(x.miejsce): \(x.klucz) bez tłumaczenia w pl.lproj")
      if let t = plik[x.klucz] { #expect(znaczniki(t) == znaczniki(x.tekst), "\(x.miejsce): \(x.klucz) — inne znaczniki formatu") }
      // Tekst w kodzie jest angielskim źródłem (domyślny język `en` nie ma pliku `.strings`).
      #expect(x.tekst.range(of: "[ąćęłńóśźżĄĆĘŁŃÓŚŹŻ]", options: .regularExpression) == nil, "\(x.miejsce): \(x.klucz) — polski tekst w kodzie")
    }
    let nadmiarowe = Set(plik.keys).subtracting(zKodu.keys).sorted()
    #expect(nadmiarowe.isEmpty, "klucze bez użycia w Sources/moduleONE: \(nadmiarowe)")
  }

  @Test func tekstyBezInterpolacjiIZPolskimiZnakami() throws {
    let plik = try plikStrings()
    for (k, v) in plik {
      #expect(!v.contains("\\("), "\(k)")
      #expect(!v.isEmpty, "\(k)")
    }
    // Plik jest w UTF-8 (polskie znaki dosłownie, nie jako \U…), marka małą literą.
    let surowy = try String(contentsOf: ekranik.appendingPathComponent("Resources/pl.lproj/Localizable.strings"), encoding: .utf8)
    #expect(surowy.contains("Przenieś modularOS do Aplikacji"))
    #expect(!surowy.contains("ReceptionOS"))
    #expect(!surowy.contains("ModuleONE"))
    #expect(!surowy.contains("ModularOS"))
  }

  /// K0-87 (DT-15): nazwa wyświetlana aplikacji = modularOS. Żaden tekst interfejsu nie nazywa aplikacji „moduleONE”
  /// — ta nazwa zostaje wyłącznie przy urządzeniu (sprzęt), a takich tekstów w pliku dziś nie ma.
  @Test func nazwaWyswietlanaModularOS() throws {
    let plik = try plikStrings()
    // Klucze tekstów o urządzeniu (sprzęt moduleONE): szczegóły Health Check po angielsku (WP-ONBOARDING2 M6,
    // słownik §4.1: moduł → „moduleONE device”).
    let oUrzadzeniu: Set<String> = [
      "status.group.module",
      "status.module.absent",
      "status.module.noDriver",
      "status.module.okCompat",
      "status.module.okDirect",
      "status.module.unconfirmed",
      "status.row.moduleOptional",
      "status.row.screen",
      "status.row.trust",
      "status.trust.no",
    ]
    // Tekst w `AppDelegate.swift` (jeden pisarz, K0-29): zmienia integrator razem z tym wpisem i plikiem `.strings`
    // (instrukcja w dzienniku DT-onb). Tylko ten klucz może jeszcze nazywać aplikację „moduleONE”.
    let czekaNaIntegratora: Set<String> = []
    for (k, v) in plik where v.contains("moduleONE") {
      #expect(oUrzadzeniu.contains(k) || czekaNaIntegratora.contains(k), "\(k): „moduleONE” w tekście aplikacji (K0-87: modularOS)")
    }
    #expect(plik["menu.quit"] == "Quit modularOS")
    #expect(plik["menu.about"] == "About modularOS")
    #expect(plik["about.title"] == "About modularOS")
    for u in try uzycia() where !czekaNaIntegratora.contains(u.klucz) && !oUrzadzeniu.contains(u.klucz) {
      #expect(!u.tekst.contains("moduleONE"), "\(u.miejsce): \(u.klucz)")
    }
    let menu = try String(contentsOf: ekranik.appendingPathComponent("Sources/moduleONE/App/MainMenu.swift"), encoding: .utf8)
    #expect(!menu.contains("NSMenu(title: \"moduleONE\")"))
    #expect(!menu.contains("labelWithString: \"moduleONE\""))
  }

  /// WP-ONBOARDING2 §3 (zastępuje DT-14): teksty menu paska po angielsku w `StatusMenuLayout` (MOCore, testowane),
  /// w pliku `.strings` zostają tylko wspólne z menu aplikacji (Settings…, Quit); dawne klucze menu paska usunięte;
  /// „Nowe zadanie…”, „Kreator…” i tablica nie wracają do `StatusMenu.swift`.
  @Test func menuPaskaPoAngielskuBezNowegoZadania() throws {
    let plik = try plikStrings()
    #expect(plik.filter { $0.key.hasPrefix("menu.daemon.") || $0.key.hasPrefix("menu.summary.") || $0.key.hasPrefix("menu.mode") }.isEmpty)
    #expect(plik["menu.settings"] == "Settings…")
    for k in ["status.newTask", "status.newTaskVoice", "status.wizard", "status.daemon.running", "status.status",
              "menu.updateHooks", "menu.module.absent"] {
      #expect(plik[k] == nil, "\(k) powinien zniknąć z menu paska")
    }
    let menu = try String(contentsOf: ekranik.appendingPathComponent("Sources/moduleONE/App/StatusMenu.swift"), encoding: .utf8)
    for zakazane in ["Nowe zadanie", "New task", "openTask", "newTask", "AppActions.wizard", "AppActions.board", "menu.board"] {
      #expect(!menu.contains(zakazane), "StatusMenu.swift: \(zakazane)")
    }
  }

  /// WP2-wpiecie-3: plik `.strings` bez powtórzonych kluczy (parser bierze ostatni wpis po cichu, więc test słownika
  /// tego nie widzi) — liczone na surowym tekście, linia po linii.
  @Test func plikBezPowtorzonychKluczy() throws {
    let surowy = try String(contentsOf: ekranik.appendingPathComponent("Resources/pl.lproj/Localizable.strings"), encoding: .utf8)
    let wpis = try NSRegularExpression(pattern: #"^"([^"\\]+)" = "#)
    var widziane: [String: Int] = [:]
    for (n, linia) in surowy.components(separatedBy: "\n").enumerated() {
      let ns = linia as NSString
      guard let m = wpis.firstMatch(in: linia, range: NSRange(location: 0, length: ns.length)) else { continue }
      let k = ns.substring(with: m.range(at: 1))
      if let pierwsza = widziane[k] { Issue.record("klucz \(k) dwa razy (linie \(pierwsza) i \(n + 1))") }
      widziane[k] = n + 1
    }
    #expect(widziane.count == (try plikStrings()).count)
  }

  /// WP2-wpiecie-3 (K0-40i): teksty aktualizacji z WP2-21a są w `L10n` — klucze z dziennika WP2-21a („Następny krok”
  /// pkt 2) w `.strings`, teksty D3 §13.8 dosłownie, a typu `UpdateTexts` (teksty poza `L10n`) nie ma w `Sources/`.
  @Test func tekstyAktualizacjiWL10n() throws {
    let plik = try plikStrings()
    // WP-ONBOARDING2 §3: pozycje aktualizacji w menu paska mają teksty w `StatusMenuLayout` (MOCore, testowane), więc
    // klucze `updates.menu.*` wyszły z pliku; reszta tekstów aktualizacji zostaje w `L10n`.
    let z21a = ["updates.prompt.title",
                "updates.prompt.relaunch", "updates.prompt.relaunchVersion", "updates.prompt.busyUnknown",
                "updates.prompt.whenIdle", "updates.prompt.interrupt", "updates.prompt.later", "updates.status.noSparkle",
                "updates.status.adhoc", "updates.status.noTeam", "updates.status.noKey", "updates.status.noFeed",
                "updates.status.notStarted", "updates.status.neverChecked", "updates.status.checking",
                "updates.status.checked", "updates.status.failed", "updates.status.lastOK", "updates.status.available",
                "updates.status.waiting", "updates.status.installing", "updates.status.channel.default",
                "updates.status.channel.beta"]
    for k in z21a { #expect(plik[k] != nil, "brak \(k)") }
    #expect(plik.keys.filter { $0.hasPrefix("updates.") }.count >= z21a.count)
    #expect(plik.keys.filter { $0.hasPrefix("updates.menu.") }.isEmpty)
    #expect(StatusMenuLayout.checkUpdates == "Check for Updates…")
    #expect(StatusMenuLayout.installUpdateTitle("1.2.3") == "Install Update 1.2.3…")
    #expect(plik["updates.prompt.title"] == "Przerwać pracę w toku?")
    #expect(plik["updates.prompt.whenIdle"] == "Zainstaluj, gdy skończą" && plik["updates.prompt.interrupt"] == "Przerwij i zainstaluj")
    // WP-ONBOARDING2 M6: szczegóły Health Check i wiersz aktualizacji po angielsku (okno przy angielskim menu).
    #expect(plik["updates.status.adhoc"] == "ad hoc signature — updates off")
    #expect(plik["updates.status.noKey"] == "public key not set (G1)")
    #expect(plik["status.fix.installUpdate"] == "Install now")
    let src = ekranik.appendingPathComponent("Sources")
    let pliki = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    #expect(pliki.count > 50)
    for plik in pliki {
      let tresc = try String(contentsOf: plik, encoding: .utf8)
      #expect(!tresc.contains("UpdateTexts"), "\(plik.lastPathComponent): UpdateTexts (teksty poza L10n)")
    }
  }
}
