// Wspólna konfiguracja widoków tablicy (D3 v2 §3.3, §3.5; D1 v2 §7.7; K0-21, K0-22a, K0-29, K0-29a; WP2-08 → WP2-24;
// kolejka Board/*: … → 08 → 24). Obie powierzchnie — okno na Macu (`MacBoardWindow`) i panel modułu (`ModuleBoard`) —
// dostają:
//   · `WKWebsiteDataStore.default()` (wspólny `localStorage`; kolizje „ring last-writer-wins” naprawia strona, WP1),
//     **bez** `WKProcessPool` (przestarzały od macOS 12); `inactiveSchedulingPolicy = .none` tylko dla okna offscreen
//     DirectUSB (WP2-20);
//   · `window.__mo = {surface, lang, build, voice, voiceInfo, shot, shotInfo, pick}` `.atDocumentStart` w głównej
//     ramce (`MoHostInfo.script(extra:)`; `build` = `CFBundleVersion` w postaci `X.Y.Z.N`, K0-08/K0-29a; pola D1 §7.7
//     z `BoardCaps`); zmiana zdolności (zgody, model mowy, mosty głosu i zrzutu WP2-25/27, ekran główny = moduł) →
//     nowe `__mo` w skryptach obu widoków (na następne ładowanie) i `window.__moCaps(e)` w obu widokach; po każdym
//     załadowaniu strony `__moCaps` jeszcze raz (zmiana w trakcie ładowania nie ginie);
//   · moduł dodatkowo `bridgeJS` (dotyk), `keyboardJS` (klawiatura Maca dla pól w Compat, K0-29a) i dzisiejsze
//     `cursor:none` — bez zmian względem `moduleone/v1`;
//   · jeden handler mostu `ekranik` (`NativeBridge`, wiadomości tylko z głównej ramki i pochodzenia tablicy);
//   · mikrofon WKWebView zawsze `.deny` (K0-22a: głos wyłącznie natywnie przez `__moVoice`, nie przez mikrofon strony);
//   · nawigacja tylko w obrębie pochodzenia tablicy (`OriginRule`), inne adresy w przeglądarce domyślnej.
// Zmiana języka (`language`, D3 §4.5) → `setLanguage`: nowe `__mo` i przeładowanie obu widoków (woła WP2-17).
import Cocoa
import MOCore
import WebKit

enum BoardWebConfig {
  /// Pochodzenie strony tablicy (`AppConfig.pageURL`; adres bez hosta — tylko z argv w trybie deweloperskim —
  /// spada na `http://127.0.0.1:<port>`).
  static let origin: OriginRule = OriginRule(board: AppConfig.pageURL)
    ?? OriginRule(scheme: "http", host: "127.0.0.1", port: AppConfig.paths.port)

  /// Język strony (`__mo.lang`); ustawia AppDelegate przed pierwszym widokiem (krok 1), potem `setLanguage`.
  static private(set) var language = "en"

  /// `__mo.build` z `CFBundleVersion` bundla (binarka z `.build/` bez `Info.plist` → `0.0.0.0`).
  static let build: String = BundleVersion.moBuild(cfBundleVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion"))

  /// Dane `__mo` dla powierzchni (pola K0-29; pola D1 — `capsNow().fields`).
  static func hostInfo(_ surface: BoardSurface) -> MoHostInfo {
    MoHostInfo(surface: surface, lang: language, build: build)
  }

  // MARK: zdolności D1 (`__mo.voice`, `voiceInfo`, `shot`, `shotInfo`, `pick`; `__moCaps`)

  /// Zdolności ostatnio wstrzyknięte w `__mo` i wysłane `__moCaps` (nil = jeszcze nie liczone).
  static private(set) var caps: BoardCaps?

  /// Zdolności teraz (wątek główny): głos = `VoiceInfo.make` z wierszy D1 `Permissions` i ustawień mostu głosu — bez
  /// mostu (przed WP2-25) `voice:false` z powodem `no-engine`, bo host nie umie nagrywać; zrzut = zgoda Nagrywanie
  /// ekranu, `mainIsModule` (Compat: ekran modułu jest ekranem z paskiem menu — zrzut pokazałby tapetę, K0-21),
  /// `relaunchNeeded` (D1-40), dostępny tylko z mostem zrzutu (WP2-27); `pick` — `NSOpenPanel` jest zawsze.
  static func currentCaps() -> BoardCaps {
    let bridge = BoardBridge.shared
    let ps = Permissions.shared
    let settings = bridge.voice?.settings ?? BoardVoiceSettings()
    var voice = VoiceInfo.make(ps.voiceEnv(language: language, settings: settings), mic: ps.micAccess(),
                               speech: ps.speechAccess())
    if bridge.voice == nil { voice = VoiceInfo(backend: voice.backend, engine: nil, reason: .noEngine) }
    if !settings.daemonRead { voice = voice.settingsUnread() }
    let shot = ShotInfo(permission: ps.screenCapture(), mainIsModule: mainIsModule(),
                        relaunchNeeded: ps.screenRelaunchNeeded)
    return BoardCaps(voice: voice, shot: shot, shotAvailable: bridge.shooter != nil, pick: true)
  }

  /// Ostatnie zdolności (liczone przy pierwszym użyciu).
  static func capsNow() -> BoardCaps {
    if let c = caps { return c }
    let c = currentCaps()
    caps = c
    return c
  }

  /// Przeliczenie; przy zmianie — nowe `__mo` w skryptach obu widoków (bez przeładowania) i `__moCaps` do obu.
  static func refreshCaps() {
    let c = currentCaps()
    guard c != caps else { return }
    let first = caps == nil
    caps = c
    log("tablica: zdolności — głos \(c.voice.usable ? "tak" : (c.voice.reason?.rawValue ?? "nie")), "
        + "zrzut \(c.shotAvailable ? c.shot.permission.rawValue : "nie")\(c.shot.mainIsModule ? " (moduł = ekran główny)" : "")")
    guard !first else { return }
    if let b = ModuleBoardController.shared.board { installScripts(b.web.configuration.userContentController, surface: .module) }
    if let w = MacBoardWindow.current { installScripts(w.web.configuration.userContentController, surface: .window) }
    pushCaps(to: nil)
  }

  /// `window.__moCaps(e)` do widoku (nil = oba).
  static func pushCaps(to surface: BoardSurface?) {
    let script = HostScript.call(.moCaps, capsNow().fields)
    for s in surface.map({ [$0] }) ?? BoardSurface.allCases { BoardBridge.shared.send(script, to: s) }
  }

  /// Strona tablicy w widoku załadowana: świeże zdolności i `__moCaps` do tego widoku.
  static func pageLoaded(_ surface: BoardSurface) {
    refreshCaps()
    pushCaps(to: surface)
  }

  /// Compat: ekran modułu jest ekranem z paskiem menu (`NSScreen.screens.first`, K0-21).
  static func mainIsModule() -> Bool {
    guard DisplayCoordinator.shared.activeKind == .usbDisplayCompat, let mod = DisplayCoordinator.shared.moduleScreen,
          let main = NSScreen.screens.first else { return false }
    return mod.frame == main.frame
  }

  /// Konfiguracja nowego widoku; `bridge` zostaje zarejestrowany jako handler `ekranik` (kontroler treści trzyma go
  /// mocno — `NativeBridge` trzyma cel słabo, więc bez cyklu).
  static func make(surface: BoardSurface, bridge: NativeBridge) -> WKWebViewConfiguration {
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .default()
    cfg.mediaTypesRequiringUserActionForPlayback = []
    installScripts(cfg.userContentController, surface: surface)
    cfg.userContentController.add(bridge, name: NativeBridge.handlerName)
    return cfg
  }

  /// Skrypty wstrzykiwane w widok (od nowa — także po zmianie języka).
  static func installScripts(_ ucc: WKUserContentController, surface: BoardSurface) {
    ucc.removeAllUserScripts()
    ucc.addUserScript(WKUserScript(source: hostInfo(surface).script(extra: capsNow().fields), injectionTime: .atDocumentStart,
                                   forMainFrameOnly: true))
    guard surface == .module else { return }
    ucc.addUserScript(WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    ucc.addUserScript(WKUserScript(source: keyboardJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    ucc.addUserScript(WKUserScript(
      source: "var s=document.createElement('style');s.textContent='html,body,*{cursor:none!important;-webkit-user-select:none}input,textarea{-webkit-user-select:text}';document.documentElement.appendChild(s);",
      injectionTime: .atDocumentEnd, forMainFrameOnly: true))
  }

  /// Ustawienie języka przed pierwszym widokiem (AppDelegate, krok 1) — bez przeładowania.
  static func setInitialLanguage(_ lang: String) { language = lang == "en" ? "en" : "pl" }

  /// Zmiana języka w locie (D3 §3.3, §4.5; wywołuje WP2-17 po `POST /api/config`): nowe `__mo` w obu widokach
  /// i przeładowanie strony tablicy. Ten sam język → nic.
  static func setLanguage(_ lang: String) {
    let l = lang == "en" ? "en" : "pl"
    guard l != language else { return }
    language = l
    log("tablica: język \(l) — nowe __mo i przeładowanie obu widoków")
    if let b = ModuleBoardController.shared.board {
      installScripts(b.web.configuration.userContentController, surface: .module)
      if b.content == .board { b.load() }
    }
    if let w = MacBoardWindow.current {
      installScripts(w.web.configuration.userContentController, surface: .window)
      w.load()
    }
  }

  /// Pochodzenie strony tablicy (wiadomości mostu, decyzje WebKit).
  static func isBoard(_ o: WKSecurityOrigin) -> Bool { origin.matches(scheme: o.protocol, host: o.host, port: o.port) }

  /// Delegat nawigacji obu powierzchni: adres spoza tablicy → przeglądarka domyślna i `.cancel` (`OriginRule`).
  static func decide(_ action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    let d = origin.navigation(url: action.request.url, linkActivated: action.navigationType == .linkActivated,
                              targetIsMainFrame: action.targetFrame?.isMainFrame)
    if d == .openExternally, let u = action.request.url {
      NSWorkspace.shared.open(u)
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  /// `window.open`/`target=_blank`: przeglądarka domyślna, bez nowego widoku.
  static func openExternally(_ action: WKNavigationAction) -> WKWebView? {
    if let u = action.request.url { NSWorkspace.shared.open(u) }
    return nil
  }
}

/// Pola D1 w `__mo` i treść `__moCaps` (D1 v2 §7.7, D3 v2 §3.5).
struct BoardCaps: Equatable {
  /// `voice` (= `voice.usable`) i `voiceInfo`.
  var voice: VoiceInfo
  /// `shotInfo`.
  var shot: ShotInfo
  /// `shot`: host umie robić zrzuty (most WP2-27); brak zgody tylko wygasza przełącznik.
  var shotAvailable: Bool
  /// `pick`: wybór folderu na Macu (`{project:"pick"}`).
  var pick: Bool

  /// `{voice, voiceInfo, shot, shotInfo, pick}` do `MoHostInfo.script(extra:)` i `__moCaps`.
  var fields: [String: Any] {
    var f = voice.fields
    for (k, v) in shot.fields(available: shotAvailable) { f[k] = v }
    f["pick"] = pick
    return f
  }
}
