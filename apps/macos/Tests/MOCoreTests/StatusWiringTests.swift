// StatusWiringTests (WP2-wpiecie-3; K0-40i, K0-32c, K0-07b; D3 v2 §3.1 pkt 12, §3.2, §6.1, §13.8): wpięcia w celu
// aplikacji, których cel testów (zależny tylko od `MOCore`) nie wywoła — strażniki źródła (`#filePath`, wzór
// `AppTerminateOrderTests` i `ModuleSurfaceWiringTests`): aktualizator w kroku 12 startu, okno „Stan” z menu statusu,
// „Zainstaluj teraz” = ta sama ścieżka co pozycja menu „Zainstaluj aktualizację X.Y.Z…”, restart z aktualizacji bez
// drugiego pytania, historia nadzorcy i wynik otwarcia dotyku w Stanie, etykiety sond doctor po polsku (każda etykieta
// z `DoctorLabels.all` ma `case` z kluczem `doctor.*`). Reguły (MOCore) wykonuje `ReportModelTests`.
// Struktura sprawdzana na źródle z zamaskowanymi komentarzami i treścią literałów; teksty — na źródle surowym bez
// linii komentarzy.
import Foundation
import MOCore
import Testing

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/StatusWiringTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Komentarze i treść literałów → spacje (te same pozycje; interpolacja `\(…)` zostaje kodem). Kopia pomocnika
/// z `AppTerminateOrderTests` (tam prywatny).
private func zamaskowane(_ src: String) -> String {
  let c = Array(src.unicodeScalars)
  var out = c
  var i = 0
  var stos: [Int] = []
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

/// Blok `{ … }` od pierwszego `{` w `znacznik` albo za nim; nil, gdy brak znacznika lub bloku.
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

private func ile(_ fragment: String, w tekst: String) -> Int { tekst.components(separatedBy: fragment).count - 1 }

private func przed(_ a: String, _ b: String, w tekst: String) -> Bool {
  guard let ra = tekst.range(of: a), let rb = tekst.range(of: b) else { return false }
  return ra.lowerBound < rb.lowerBound
}

private func surowe(_ sciezka: String) throws -> String {
  try String(contentsOf: ekranik.appendingPathComponent(sciezka), encoding: .utf8)
}

/// Źródło zamaskowane (struktura).
private func kod(_ sciezka: String) throws -> String {
  let src = try surowe(sciezka)
  #expect(!src.contains("\"\"\""), "\(sciezka): literał wieloliniowy — maskowanie go nie obsługuje")
  #expect(!src.contains("#\""), "\(sciezka): literał surowy — maskowanie go nie obsługuje")
  return zamaskowane(src)
}

/// Źródło surowe bez linii komentarzy (teksty i klucze `L10n`).
private func bezKomentarzy(_ sciezka: String) throws -> String {
  try surowe(sciezka).components(separatedBy: "\n")
    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
}

private func plikStrings() throws -> [String: String] {
  let data = try Data(contentsOf: ekranik.appendingPathComponent("Resources/pl.lproj/Localizable.strings"))
  let p = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
  return try #require(p as? [String: String])
}

@Suite struct StatusWiringTests {
  /// D3 §3.1 pkt 12: `AppUpdater.shared.start()` raz, w `applicationDidFinishLaunching`, po menu (8), module (9)
  /// i kroku 11, jako ostatni krok (za nim tylko linia `lifecycle.updates`), nigdy w gałęzi „Przenieś” (K0-02).
  @Test func aktualizatorWKroku12NaKoncuStartu() throws {
    let src = try kod("Sources/moduleONE/App/AppDelegate.swift")
    #expect(ile("AppUpdater.shared.start()", w: src) == 1)
    #expect(ile("AppUpdater.shared.start", w: src) == 1)                   // akceptacja: grep -n … → 1
    let start = try #require(blok(po: "func applicationDidFinishLaunching(", w: src))
    #expect(start.contains("AppUpdater.shared.start()"))
    let przenies = try #require(blok(po: "if case let .mustMove(problem) = location", w: start))
    #expect(!przenies.contains("AppUpdater"))
    #expect(przed("installStatusMenu()", "AppUpdater.shared.start()", w: start))
    #expect(przed("startModule()", "AppUpdater.shared.start()", w: start))
    #expect(przed("MacBoardWindow.wasOpen", "AppUpdater.shared.start()", w: start))
    let r = try #require(start.range(of: "AppUpdater.shared.start()"))
    let ogon = String(start[r.upperBound...])
    #expect(ogon.contains("lifecycleLog("))
    for krok in ["startModule", "MacBoardWindow", "installStatusMenu", "startLoginEnvAndDaemon", "MainMenu.install"] {
      #expect(!ogon.contains(krok), "\(krok) po starcie aktualizatora")
    }
    // Restart z aktualizacji bez drugiego pytania o pracę w toku (D3 §3.1, §13.8).
    let koniec = try #require(blok(po: "func applicationShouldTerminate(", w: src))
    #expect(koniec.contains("AppUpdater.shared.relaunchingForUpdate"))
    // Ani przy zamknięciu, o które prosi aktualizator z gita (`@@ zamknij`, jego osascript quit).
    #expect(koniec.contains("GitUpdater.shared.quittingForUpdate"))
    #expect(koniec.contains("UpdateQuitPolicy.asksAboutBusyWork("))
  }

  /// D3 §3.2: „Status…” w menu statusu (bez skrótu) otwiera okno Stanu — akcja ustawiana w `installStatusMenu()`.
  @Test func oknoStanuZMenuStatusu() throws {
    let app = try kod("Sources/moduleONE/App/AppDelegate.swift")
    let menu = try #require(blok(po: "private func installStatusMenu()", w: app))
    #expect(menu.contains("AppActions.shared.openStatus = { StatusWindow.show() }"))
    #expect(ile("AppActions.shared.openStatus", w: app) == 1)
    // WP-ONBOARDING2 §3.3: „Health Check…” (dawne „Status…”) = `AppActions.openStatus`, wyszarzone bez niego.
    let pasek = try bezKomentarzy("Sources/moduleONE/App/StatusMenu.swift")
    // Onboarding 2: dawne „Health Check…” prowadzi do okna Set Up na „This Mac”; pozycje zawsze aktywne.
    #expect(pasek.contains("@objc func healthCheck(_ sender: Any?) { HubWindow.show(.thisMac) }"))
    #expect(pasek.contains("case #selector(updateHooks(_:)), #selector(healthCheck(_:)), #selector(showGuide(_:)), #selector(setupMac(_:)):"))
    let akcje = try kod("Sources/moduleONE/App/MainMenu.swift")
    #expect(akcje.contains("case #selector(status(_:)): return openStatus != nil"))
    #expect(akcje.contains("@objc func status(_ sender: Any?) { openStatus?() }"))
    // „Check for Updates…” tylko przy działającym aktualizatorze (otwarta bramka, WP2-21a); bez Sparkle (build lokalny)
    // — droga z gita, gdy jej bramka jest otwarta, inaczej pozycji nie ma.
    let pasekKod = try kod("Sources/moduleONE/App/StatusMenu.swift")
    let wpis = try #require(blok(po: "private func updateEntry()", w: pasekKod))
    #expect(przed("if u.started { return .check }", "let g = GitUpdater.shared", w: wpis), "Sparkle ma pierwszeństwo")
    #expect(przed("guard g.enabled else { return nil }", "return .available(changes: c.changes)", w: wpis))
    #expect(pasekKod.contains("return GitUpdater.shared.enabled ? !GitUpdater.shared.busy : AppUpdater.shared.canCheck"))
    let pozycje = try kod("Sources/moduleONE/App/StatusMenuItems.swift")
    #expect(pozycje.contains("case .checkUpdates: return item(StatusMenuLayout.checkUpdates, #selector(StatusMenuActions.checkUpdates(_:)), target)"))
  }

  /// WP-ONBOARDING2 §3 (zastępuje DT-14): menu paska składa wyłącznie `StatusMenuLayout.entries` (układ testowany
  /// w `StatusMenuLayoutTests`), pozycje buduje `StatusMenuItems` — `rebuild()` nie dokłada nic obok układu; bez tablicy,
  /// nowych zadań i kreatora; moduł nieobecny na USB → `modulePresent: false`; pozycja hooków otwiera Health Check
  /// z kartą hooków (ta sama ścieżka co karta w oknie, K0-16); agenci z haka widgetu, zapas `AgentsSnapshot.path`.
  @Test func menuPaskaZUkladuDT14() throws {
    let pasek = try kod("Sources/moduleONE/App/StatusMenu.swift")
    let budowa = try #require(blok(po: "private func rebuild()", w: pasek))
    #expect(budowa.contains("StatusMenuLayout.entries(input())"))
    #expect(pasek.contains("modulePresent: ModuleDevice.usbPresence == .absent ? false : nil"))
    #expect(ile("menu.addItem(", w: pasek) == 1)
    // pozycja z układu, nagłówek dostaje tylko akcję „otwórz widget” — nic obok układu.
    #expect(ile("StatusMenuItems.make(e,", w: budowa) == 1 && ile("menu.addItem(item)", w: budowa) == 1)
    for zakazane in ["openTask", "newTask", "newVoiceTask", "AppActions.wizard", "AppActions.board", "sessions"] {
      #expect(!pasek.contains(zakazane), "\(zakazane) w menu paska")
    }
    // Onboarding 2 (projekt §2): pozycje hooków otwierają Set Up na kroku Connect.
    #expect(pasek.contains("@objc func updateHooks(_ sender: Any?) { HubWindow.show(.connect) }"))
    #expect(pasek.contains("WidgetController.shared.onSnapshotForMenu = {"))
    #expect(pasek.contains("LocalHTTP.shared.get(port: port, path: AgentsSnapshot.path, timeoutMs: 1500)"))
    let widget = try kod("Sources/moduleONE/Widget/WidgetController.swift")
    #expect(ile("onSnapshotForMenu?(", w: widget) == 3, "migawka, zerwanie łącza, stop()")
  }

  /// DT-14 (K0-86): Stan bez modułu = jeden wiersz „wyłączony” (INFO), nie błąd — wiersze dotyku, transportu, obrazu
  /// i sterownika tylko przy podłączonym module.
  @Test func stanBezModuluTylkoWierszWylaczony() throws {
    let model = try kod("Sources/moduleONE/Status/StatusModel.swift")
    let modul = try #require(blok(po: "private func moduleRows()", w: model))
    #expect(przed("guard ModuleDevice.usbPresence != .absent else { return [moduleOffRow()] }", "TouchOpenResult.infer(", w: modul))
    #expect(przed("guard ModuleDevice.usbPresence != .absent else { return [moduleOffRow()] }", "StatusRules.driver(", w: modul))
    let wylaczony = try #require(blok(po: "private func moduleOffRow()", w: model))
    #expect(wylaczony.contains(".info"))
    #expect(!wylaczony.contains(".warn") && !wylaczony.contains(".fail"))
  }

  /// D3 §6.1: „Zainstaluj teraz” w wierszu „Aktualizacje” = `AppUpdater.resumePendingInstall()`, ta sama ścieżka co
  /// pozycja menu statusu „Zainstaluj aktualizację X.Y.Z…”; aktywny tylko przy odłożonym bloku instalacji.
  @Test func zainstalujTerazTaSamaSciezkaCoMenu() throws {
    let model = try kod("Sources/moduleONE/Status/StatusModel.swift")
    let wykonaj = try #require(blok(po: "func perform(_ fix: StatusFix, row id: String)", w: model))
    #expect(wykonaj.contains("case .installUpdate: AppUpdater.shared.resumePendingInstall()"))
    let mozna = try #require(blok(po: "func canPerform(_ fix: StatusFix)", w: model))
    #expect(mozna.contains("case .installUpdate: return AppUpdater.shared.pendingInstallVersion != nil"))
    let wiersz = try #require(blok(po: "private func updatesRow()", w: model))
    #expect(wiersz.contains("StatusRules.updates(state, installDeferred: u.pendingInstallVersion != nil)"))
    #expect(wiersz.contains("level,") && wiersz.contains("fix)"))
    let pasek = try kod("Sources/moduleONE/App/StatusMenu.swift")
    let pozycja = try #require(blok(po: "@objc func installUpdate(_ sender: Any?)", w: pasek))
    // Odłożona instalacja → ta sama ścieżka co „Install now”; samo przypomnienie Sparkle (od 16.11 pozycja menu zamiast
    // kropki na ikonie) → okno Sparkle.
    #expect(pozycja.contains("if AppUpdater.shared.pendingInstallVersion != nil { AppUpdater.shared.resumePendingInstall() }"))
    #expect(pozycja.contains("else { AppUpdater.shared.checkNow() }"))
    let okno = try bezKomentarzy("Sources/moduleONE/Status/StatusWindow.swift")
    #expect(okno.contains(#"case .installUpdate: return L10n.t("status.fix.installUpdate", "Install now")"#))
  }

  /// K0-32c: dotyk z wynikiem otwarcia (brak zgody → Monitorowanie wejścia), historia nadzorcy (restarty, kod
  /// wyjścia) z każdego stanu nadzorcy, „Projekty” z `GET /api/projects`.
  @Test func lukiStanuWpiete() throws {
    let app = try kod("Sources/moduleONE/App/AppDelegate.swift")
    let stan = try #require(blok(po: "private func daemonStateChanged(_ s: SupervisorState)", w: app))
    #expect(stan.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("supervisorHistory.observe(s)"))
    #expect(ile("supervisorHistory.observe(", w: app) == 1)
    let model = try kod("Sources/moduleONE/Status/StatusModel.swift")
    let modul = try #require(blok(po: "private func moduleRows()", w: model))
    #expect(modul.contains("TouchOpenResult.infer(accessGranted: Permissions.shared.status(.inputMonitoring).isAllowed"))
    #expect(modul.contains("StatusRules.touch(touch, modulePresent: ModuleDevice.usbPresence == .present)"))
    let wykonaj = try #require(blok(po: "func perform(_ fix: StatusFix, row id: String)", w: model))
    #expect(wykonaj.contains("case .openInputMonitoring: Permissions.shared.openSettings(.inputMonitoring)"))
    let demon = try #require(blok(po: "private func daemonRows()", w: model))
    #expect(demon.contains("StatusTexts.supervisorHistory(h)"))
    let odswiez = try #require(blok(po: "func refresh(probe withProbe: Bool)", w: model))
    #expect(odswiez.contains("ProjectCount.from(status: status, body:"))
    let ustawienia = try #require(blok(po: "private func settingsRows()", w: model))
    #expect(ile("projectsRow", w: ustawienia) == 3)                         // definicja + w obu gałęziach
  }

  /// K0-32c: etykiety sond `dockd doctor` przetłumaczone (od WP-ONBOARDING2 M6 po angielsku) — każda etykieta techniczna z `DoctorLabels.all` ma w
  /// `StatusTexts.doctorLabel` własny `case` z kluczem `doctor.*`, a wiersz sondy używa tłumaczenia.
  @Test func etykietySondDoctorPoPolsku() throws {
    let model = try bezKomentarzy("Sources/moduleONE/Status/StatusModel.swift")
    let cialo = try #require(blok(po: "static func doctorLabel(_ label: String) -> String", w: model))
    for etykieta in DoctorLabels.all {
      #expect(ile("case \"\(etykieta)\": return L10n.t(\"doctor.", w: cialo) == 1, "\(etykieta)")
    }
    #expect(ile("case \"", w: cialo) == DoctorLabels.all.count)
    #expect(cialo.contains("default: return label"))
    #expect(model.contains("StatusTexts.doctorLabel(l.label)"))
    let plik = try plikStrings()
    #expect(plik.keys.filter { $0.hasPrefix("doctor.") }.count == DoctorLabels.all.count)
  }
}
