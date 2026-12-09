// Menu główne (K0-09, D3 v2 §3.2; WP2-07; DT-15: nazwa wyświetlana modularOS i teksty po angielsku, K0-87) —
// zastępuje `installEditMenu()` z Board/BoardKeyboard.swift, które zostaje tam nieużywane do WP2-08 (kolejka Board/*).
// Pozycje dokładnie z K0-09: **modularOS** (About modularOS · Settings… ⌘, · Quit modularOS ⌘Q) · **Edit** (Undo ⌘Z,
// Redo ⇧⌘Z, Cut ⌘X, Copy ⌘C, Paste ⌘V, Select All ⌘A — pola w WKWebView i SwiftUI, także pole tablicy na module
// z klawiaturą Maca) · **Window** (Close ⌘W, Board ⌘1). Bez `windowsMenu` (AppKit dopisałby listę okien i pozycje spoza K0-09); ⌘N/⇧⌘N w oknie tablicy
// obsługuje strona (D1 v2 D1-26). Menu działa także jako akcesorium (`.accessory`): skróty idą przez `mainMenu`, choć
// paska menu nie widać.
//
// Tu też wspólne elementy obu menu: `AppActions` (akcje; nil = pozycja wyszarzona, póki okna nie ma — Tablica WP2-08,
// Kreator WP2-12, Stan WP2-16, Ustawienia WP2-17; kolejne pakiety przypisują je w AppDelegate), `L10n` (teksty
// natywne z `Resources/pl.lproj/Localizable.strings`, język z `language` demona, nie z systemu — D3 §5.4)
// i okno „About modularOS” (wersja, `Contents/Resources/ThirdParty/` jako lista plików, D3 §2.5).
import Cocoa
import MOCore

// MARK: - teksty

/// Teksty interfejsu (D3 v2 §5.4): klucz + tekst angielski w kodzie (źródło; `language = en` nie ma pliku `.strings`
/// i bierze teksty z kodu). Każde wywołanie ma postać `L10n.t("klucz", "tekst")` z literałami w jednej linii —
/// `LocalizableStringsTests` pilnuje, że `Resources/pl.lproj/Localizable.strings` (tłumaczenie) ma dokładnie te same
/// klucze i te same znaczniki formatu. Domyślny język = `en` (wydanie publiczne, 16.11.2026).
enum L10n {
  /// `language` z ustawień demona (K0-13); ustawia AppDelegate przed pierwszym tekstem.
  static var language = "en" { didSet { if language != oldValue { table = nil } } }
  private static var table: [String: String]?

  static func t(_ key: String, _ fallback: String) -> String {
    if table == nil { table = language == "en" ? [:] : (load(language) ?? [:]) }
    return table?[key] ?? fallback
  }

  private static func load(_ lang: String) -> [String: String]? {
    guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: lang),
          let data = try? Data(contentsOf: url),
          let d = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: String]
    else { return nil }
    return d
  }

  /// Odmiana polska po liczbie: 1 → `one`, 2–4 (poza 12–14) → `few`, reszta (0, 5–21, 25…) → `many`.
  static func plural(_ n: Int, one: String, few: String, many: String) -> String {
    if n == 1 { return one }
    let d = n % 10, h = n % 100
    return (2...4).contains(d) && !(12...14).contains(h) ? few : many
  }

  /// „2 zadania w toku zostaną przerwane; 1 oczekujące pytanie wróci do terminala.” (D3 §3.1, przy zamknięciu
  /// i przy Relaunch). Pusty napis, gdy nic nie jest w toku.
  static func busyDescription(_ s: BusySnapshot) -> String {
    var parts: [String] = []
    if s.tasksRunning > 0 {
      parts.append(String(format: plural(s.tasksRunning,
        one: L10n.t("busy.tasks.one", "%ld running task will be stopped"),
        few: L10n.t("busy.tasks.few", "%ld running tasks will be stopped"),
        many: L10n.t("busy.tasks.many", "%ld running tasks will be stopped")), s.tasksRunning))
    }
    if s.pending > 0 {
      parts.append(String(format: plural(s.pending,
        one: L10n.t("busy.pending.one", "%ld pending question will go back to the terminal"),
        few: L10n.t("busy.pending.few", "%ld pending questions will go back to the terminal"),
        many: L10n.t("busy.pending.many", "%ld pending questions will go back to the terminal")), s.pending))
    }
    return parts.isEmpty ? "" : parts.joined(separator: "; ") + "."
  }

}

/// Nazwa aplikacji na ekranie (K0-87, DT-15): wartość zlokalizowana z `{pl,en}.lproj/InfoPlist.strings`, potem
/// `CFBundleName` (`MO_NAZWA_WYSW` w `lib-app.sh`), zapas „modularOS” dla binarki spoza `.app`. Niezlokalizowany
/// `CFBundleDisplayName` to nazwa pliku pakietu (moduleONE, warunek nazwy „modularOS” w Finderze), więc nie jest
/// nazwą na ekranie. Urządzenie nadal nazywa się moduleONE; identyfikator i wykonywalny bez zmian.
enum AppName {
  static let fallback = "modularOS"

  static var display: String { resolve(localized: Bundle.main.localizedInfoDictionary, info: Bundle.main.infoDictionary) }

  /// Pierwsza niepusta z: zlokalizowany `CFBundleDisplayName`, zlokalizowany `CFBundleName`, `CFBundleName`.
  /// Pomija „Ekranik” (stary build.sh) i nazwę pliku wykonywalnego (moduleONE), inaczej `fallback`.
  static func resolve(localized: [String: Any]?, info: [String: Any]?) -> String {
    let info = info ?? [:]
    let executable = info["CFBundleExecutable"] as? String
    let candidates = [localized?["CFBundleDisplayName"], localized?["CFBundleName"], info["CFBundleName"]]
    for case let v as String in candidates where !v.isEmpty && v != "Ekranik" && v != executable { return v }
    return fallback
  }
}

// MARK: - akcje

/// Akcje menu głównego i menu statusu (cel pozycji menu). Akcja nil → pozycja wyszarzona.
final class AppActions: NSObject, NSMenuItemValidation {
  static let shared = AppActions()

  /// Okno tablicy na Macu (WP2-08).
  var openBoard: (() -> Void)?
  /// Onboarding w 4 krokach (DT-18; zastępuje kreator WP2-12, K0-88) — bez pozycji w menu paska (K0-85).
  var openWizard: (() -> Void)?
  /// „Stan” (WP2-16).
  var openStatus: (() -> Void)?
  /// Ustawienia (WP2-17).
  var openSettings: (() -> Void)?
  /// Okno „Set Up This Mac” na wskazanej stronie (WP-ENABLER etap 2: menu paska, Health Check, Settings, przewodnik).
  var openSetup: ((SetupPage) -> Void)?
  /// Menu statusu: „Tablica: błąd — uruchom ponownie” (AppDelegate: `retry()`/`start()` nadzorcy).
  var retryDaemon: (() -> Void)?
  /// „Start” przy usłudze w oknie Set Up (gotowa aplikacja: jedyny gest zgody na start usługi).
  var startDaemonFromSetUp: (() -> Void)?
  /// Menu statusu: „Moduł: brak sterownika — napraw…” (WP2-10/14).
  var repairDriver: (() -> Void)?

  @objc func showAbout(_ sender: Any?) { AboutWindow.show() }
  @objc func board(_ sender: Any?) { openBoard?() }
  @objc func wizard(_ sender: Any?) { openWizard?() }
  @objc func status(_ sender: Any?) { openStatus?() }
  @objc func settings(_ sender: Any?) { openSettings?() }
  @objc func daemonRetry(_ sender: Any?) { retryDaemon?() }
  @objc func driverRepair(_ sender: Any?) { repairDriver?() }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    switch item.action {
    case #selector(board(_:)): return openBoard != nil
    case #selector(wizard(_:)): return openWizard != nil
    case #selector(status(_:)): return openStatus != nil
    case #selector(settings(_:)): return openSettings != nil
    case #selector(daemonRetry(_:)): return retryDaemon != nil
    case #selector(driverRepair(_:)): return repairDriver != nil
    default: return true
    }
  }
}

// MARK: - menu główne

enum MainMenu {
  static func install() {
    let a = AppActions.shared
    let bar = NSMenu()

    let app = NSMenu(title: AppName.display)
    app.addItem(item(L10n.t("menu.about", "About modularOS"), #selector(AppActions.showAbout(_:)), target: a))
    app.addItem(item(L10n.t("menu.settings", "Settings…"), #selector(AppActions.settings(_:)), key: ",", target: a))
    app.addItem(.separator())
    app.addItem(item(L10n.t("menu.quit", "Quit modularOS"), #selector(NSApplication.terminate(_:)), key: "q"))
    add(app, to: bar)

    let edit = NSMenu(title: L10n.t("menu.edit", "Edit"))
    edit.addItem(item(L10n.t("menu.undo", "Undo"), Selector(("undo:")), key: "z"))
    edit.addItem(item(L10n.t("menu.redo", "Redo"), Selector(("redo:")), key: "z", mods: [.command, .shift]))
    edit.addItem(.separator())
    edit.addItem(item(L10n.t("menu.cut", "Cut"), #selector(NSText.cut(_:)), key: "x"))
    edit.addItem(item(L10n.t("menu.copy", "Copy"), #selector(NSText.copy(_:)), key: "c"))
    edit.addItem(item(L10n.t("menu.paste", "Paste"), #selector(NSText.paste(_:)), key: "v"))
    edit.addItem(item(L10n.t("menu.selectAll", "Select All"), #selector(NSText.selectAll(_:)), key: "a"))
    add(edit, to: bar)

    let window = NSMenu(title: L10n.t("menu.window", "Window"))
    window.addItem(item(L10n.t("menu.close", "Close"), #selector(NSWindow.performClose(_:)), key: "w"))
    window.addItem(item(L10n.t("menu.board", "Board"), #selector(AppActions.board(_:)), key: "1", target: a))
    add(window, to: bar)

    NSApp.mainMenu = bar
  }

  /// Pozycja menu; `target` nil = łańcuch odpowiedzi (pola tekstowe, okno kluczowe, NSApp).
  static func item(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = [.command],
                   target: AnyObject? = nil) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
    if !key.isEmpty { i.keyEquivalentModifierMask = mods }
    i.target = target
    return i
  }

  private static func add(_ menu: NSMenu, to bar: NSMenu) {
    let holder = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
    holder.submenu = menu
    bar.addItem(holder)
  }
}

// MARK: - O programie

/// „About modularOS”: nazwa wyświetlana (K0-87), wersja (`CFBundleShortVersionString` + `CFBundleVersion`, K0-08), receptionOS
/// i składniki obce z `Contents/Resources/ThirdParty/` jako lista plików bez parsowania (D3 §2.5, §15.4).
final class AboutWindow: NSObject, NSWindowDelegate {
  private static var current: AboutWindow?
  let window: NSWindow

  static func show() {
    let w = current ?? AboutWindow()
    current = w
    WindowRegistry.shared.show(w.window, kind: .about)
  }

  private override init() {
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 300), styleMask: [.titled, .closable],
                      backing: .buffered, defer: false)
    super.init()
    window.title = L10n.t("about.title", "About modularOS")
    window.delegate = self

    let info = Bundle.main.infoDictionary ?? [:]
    let version: String
    if let v = info["CFBundleShortVersionString"] as? String, let b = info["CFBundleVersion"] as? String {
      version = String(format: L10n.t("about.version", "Version %@ (%@)"), v, b)
    } else {
      version = L10n.t("about.version.dev", "Development build")
    }
    let thirdParty = Bundle.main.resourceURL?.appendingPathComponent("ThirdParty")
    let names = thirdParty.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }?
      .filter { !$0.hasPrefix(".") }.sorted() ?? []

    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
    let name = NSTextField(labelWithString: AppName.display)
    name.font = .boldSystemFont(ofSize: 16)
    let ver = NSTextField(labelWithString: version)
    ver.isSelectable = true
    let maker = NSTextField(labelWithString: L10n.t("about.maker", "© receptionOS"))
    maker.textColor = .secondaryLabelColor
    let tpTitle = NSTextField(labelWithString: L10n.t("about.thirdParty", "Third-party components and their licenses:"))
    tpTitle.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
    let tpList = NSTextField(wrappingLabelWithString: names.isEmpty ? L10n.t("about.thirdParty.none", "none in this copy (development build)")
                                                                    : names.joined(separator: "\n"))
    tpList.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    tpList.isSelectable = true
    var views: [NSView] = [icon, name, ver, maker, tpTitle, tpList]
    if let dir = thirdParty, !names.isEmpty {
      let open = NSButton(title: L10n.t("about.thirdParty.show", "Show license files"), target: nil, action: nil)
      open.bezelStyle = .rounded
      open.target = self
      open.action = #selector(showLicenses(_:))
      licensesDir = dir
      views.append(open)
    }
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 8
    stack.setCustomSpacing(16, after: maker)
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
    stack.translatesAutoresizingMaskIntoConstraints = false
    let content = NSView()
    content.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: content.leadingAnchor), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      stack.topAnchor.constraint(equalTo: content.topAnchor), stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
      tpList.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
    ])
    window.contentView = content
    window.setContentSize(content.fittingSize)
  }

  private var licensesDir: URL?

  @objc private func showLicenses(_ sender: Any?) {
    if let d = licensesDir { NSWorkspace.shared.open(d) }
  }

  func windowWillClose(_ notification: Notification) {
    if AboutWindow.current === self { AboutWindow.current = nil }
  }
}
