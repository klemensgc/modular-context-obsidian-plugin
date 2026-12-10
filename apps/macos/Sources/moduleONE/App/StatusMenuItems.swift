// Pozycje menu paska (WP-ONBOARDING2 §3): `StatusMenuEntry` (MOCore, `StatusMenuLayout`) → `NSMenuItem`. Plik bez
// typów aplikacji poza protokołem akcji — kompiluje go też narzędzie zrzutów toru MENU (prawdziwe `NSMenu`
// w uprzęży). Kropka ● przy pozycjach „czeka na ciebie” = bursztyn
// `#f3bb52` 8 pt (obraz pozycji, nie szablon). Zdanie pod tytułem: `NSMenuItem.subtitle` (macOS 14.4+), na 14.0–14.3
// to samo zdanie w `toolTip`. Pozostałe pozycje akcji mają symbol SF Symbols z `StatusMenuEntry.symbol` (szablon,
// bierze kolor menu), żeby wszystkie stały w jednej kolumnie z systemową ikoną Quit.
import AppKit
import MOCore

/// Cel akcji pozycji menu (żywy: `StatusMenu`; w uprzęży zrzutów: atrapa).
@objc protocol StatusMenuActions: AnyObject {
  func restartService(_ sender: Any?)
  func updateHooks(_ sender: Any?)
  func installUpdate(_ sender: Any?)
  /// „Update modularOS… · N changes” (build lokalny, aktualizacja z gita — AKTUALIZACJE).
  func updateApp(_ sender: Any?)
  /// `representedObject` = identyfikator agenta.
  func jumpToAgent(_ sender: NSMenuItem)
  func repairDriver(_ sender: Any?)
  func toggleSounds(_ sender: Any?)
  /// `representedObject` = identyfikator taba; `state == .on` = tab jest w skupieniu (klik zdejmuje).
  func toggleFocusTab(_ sender: NSMenuItem)
  func clearFocus(_ sender: Any?)
  /// FOLLOW: `representedObject` = id do `POST /api/follow`; `state == .on` = śledzony (klik zdejmuje). Opcjonalne,
  /// żeby atrapy uprzęży zrzutów sprzed FOLLOW nadal się kompilowały.
  @objc optional func toggleFollow(_ sender: NSMenuItem)
  @objc optional func unfollowAll(_ sender: Any?)
  func restartForMode(_ sender: Any?)
  func showGuide(_ sender: Any?)
  func setupMac(_ sender: Any?)
  func healthCheck(_ sender: Any?)
  func openSettings(_ sender: Any?)
  func checkUpdates(_ sender: Any?)
  /// Sejf (2A): okno Secrets na karcie Access. Opcjonalne — atrapy uprzęży zrzutów kompilują się bez niego.
  @objc optional func openSecrets(_ sender: Any?)
  /// Onboarding 2: „Your notes are ready” → Set Up na kroku Learn. Opcjonalne (atrapy uprzęży).
  @objc optional func openNotes(_ sender: Any?)
  /// „Talk to the modularOS guide…” → pole przewodnika z przygotowanym tekstem. Opcjonalne (atrapy uprzęży).
  @objc optional func askClaude(_ sender: Any?)
  /// Pozycja podmenu „Visible in the notch”: `representedObject` = `NotchMenuItem.Target` w pudełku
  /// (`NotchMenuTarget`); klik przełącza widoczność przy wcięciu. Opcjonalne (atrapy uprzęży).
  @objc optional func toggleNotch(_ sender: NSMenuItem)
  /// „N requests are waiting for you”: otwiera czekającą prośbę Multiplayera. Opcjonalne (atrapy uprzęży).
  @objc optional func openWaiting(_ sender: Any?)
}

/// Cel pozycji podmenu „Visible in the notch” w `representedObject`.
final class NotchMenuTarget: NSObject {
  let target: NotchMenuItem.Target
  init(_ t: NotchMenuItem.Target) { target = t }
}

enum StatusMenuItems {
  /// `settingsTitle` / `quitTitle` z `L10n` (te same klucze co menu aplikacji).
  static func make(_ e: StatusMenuEntry, target: StatusMenuActions, settingsTitle: String = "Settings…",
                   quitTitle: String = "Quit modularOS") -> NSMenuItem {
    let i = base(e, target: target, settingsTitle: settingsTitle, quitTitle: quitTitle)
    if let name = e.symbol, let img = symbol(name) { i.image = img }
    return i
  }

  /// Symbol SF Symbols jako szablon (nil = brak symbolu w systemie).
  static func symbol(_ name: String) -> NSImage? {
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
    img.isTemplate = true
    return img
  }

  private static func base(_ e: StatusMenuEntry, target: StatusMenuActions, settingsTitle: String,
                           quitTitle: String) -> NSMenuItem {
    switch e {
    case let .header(text): return info(text)
    case let .hint(text): return info(text)
    case .restartService:
      return dotted(item(StatusMenuLayout.restartService, #selector(StatusMenuActions.restartService(_:)), target))
    case let .hooks(h):
      let i = item(h.title, #selector(StatusMenuActions.updateHooks(_:)), target)
      setSubtitle(i, h.sentence)
      return h.dot ? dotted(i) : i
    case let .installUpdate(v):
      return dotted(item(StatusMenuLayout.installUpdateTitle(v), #selector(StatusMenuActions.installUpdate(_:)), target))
    case let .waiting(w):
      let i = item(StatusMenuLayout.agentTitle(w.name), #selector(StatusMenuActions.jumpToAgent(_:)), target)
      i.representedObject = w.id
      setSubtitle(i, StatusMenuLayout.agentSentence(w.ask))
      return dotted(i)
    case let .updateApp(n):
      return item(StatusMenuLayout.updateAppTitle(n), #selector(StatusMenuActions.updateApp(_:)), target)
    case let .restartToUpdate(n):
      let i = item(StatusMenuLayout.restartToUpdateTitle(n), #selector(StatusMenuActions.updateApp(_:)), target)
      setSubtitle(i, StatusMenuLayout.restartToUpdateSentence)
      return i
    case let .preparingUpdate(n): return info(StatusMenuLayout.preparingTitle(n))
    case .prepareFailed:
      return item(StatusMenuLayout.prepareFailedTitle, #selector(StatusMenuActions.updateApp(_:)), target)
    case let .pendingRequests(n): return dotted(info(StatusMenuLayout.pendingRequests(n)))
    case let .moreWaiting(n): return info(StatusMenuLayout.moreWaiting(n))
    case let .module(m):
      guard m == .noDriver else { return info(StatusMenuLayout.moduleTitle(m)) }
      return item(StatusMenuLayout.moduleTitle(m), #selector(StatusMenuActions.repairDriver(_:)), target)
    case .separator: return .separator()
    case .glauka: return glauka()
    case .glaukaDesk: return glaukaDesk()
    case let .help(items):
      // Galeria 1A: jedno podmenu „Help ▸” (pozycje działają jak dotąd, z tymi samymi akcjami).
      let top = NSMenuItem(title: StatusMenuLayout.help, action: nil, keyEquivalent: "")
      let sub = NSMenu()
      sub.autoenablesItems = false
      for e in items { sub.addItem(make(e, target: target, settingsTitle: settingsTitle, quitTitle: quitTitle)) }
      top.submenu = sub
      return top
    case let .perspective(active, names, needClaude):
      // Galeria 1A: szkielet „Perspective ▸” — lista z ✓; wybór zasila pakiet 2A (`GlaukaStatusToggle.choose`).
      let top = NSMenuItem(title: StatusMenuLayout.perspectiveTitle(active), action: nil, keyEquivalent: "")
      let sub = NSMenu()
      sub.autoenablesItems = false
      for n in names {
        let i = NSMenuItem(title: n, action: #selector(GlaukaStatusToggle.choosePerspective(_:)), keyEquivalent: "")
        i.target = GlaukaStatusToggle.shared
        i.representedObject = n
        i.state = n == active ? .on : .off
        i.isEnabled = !(needClaude && n != "Glauka")
        sub.addItem(i)
      }
      top.submenu = sub
      return top
    case let .secrets(n): return item(VaultCopy.menuItem(active: n), #selector(StatusMenuActions.openSecrets(_:)), target)
    case let .sounds(on):
      return item(StatusMenuLayout.soundsTitle(on: on), #selector(StatusMenuActions.toggleSounds(_:)), target)
    case let .focus(title, tabs): return focusItem(title, tabs: tabs, target: target)
    case let .following(title, items): return followingItem(title, items: items, target: target)
    case .restartForMode:
      return dotted(item(StatusMenuLayout.restartForMode, #selector(StatusMenuActions.restartForMode(_:)), target))
    case .showGuide: return item(StatusMenuLayout.showGuide, #selector(StatusMenuActions.showGuide(_:)), target)
    case .setupMac: return item(StatusMenuLayout.setupMac, #selector(StatusMenuActions.setupMac(_:)), target)
    case .healthCheck: return item(StatusMenuLayout.healthCheck, #selector(StatusMenuActions.healthCheck(_:)), target)
    // Onboarding 2 (kadr 7.1): „Set Up…” otwiera jedno okno (ta sama akcja co dawne „Set Up This Mac…”).
    case .setUp: return item(StatusMenuLayout.setUp, #selector(StatusMenuActions.setupMac(_:)), target)
    case let .learning(p): return info(StatusMenuLayout.learning(p))
    case .notesReady: return item(StatusMenuLayout.notesReady, #selector(StatusMenuActions.openNotes(_:)), target)
    case .askClaude: return item(StatusMenuLayout.askClaude, #selector(StatusMenuActions.askClaude(_:)), target)
    case let .notch(n): return notchItem(n, target: target)
    case let .peopleWaiting(n):
      return dotted(item(StatusMenuLayout.peopleWaiting(n), #selector(StatusMenuActions.openWaiting(_:)), target))
    case .settings:
      return item(settingsTitle, #selector(StatusMenuActions.openSettings(_:)), target, key: ",")
    case .checkUpdates: return item(StatusMenuLayout.checkUpdates, #selector(StatusMenuActions.checkUpdates(_:)), target)
    case .quit:
      let i = NSMenuItem(title: quitTitle, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
      i.keyEquivalentModifierMask = [.command]
      return i
    }
  }

  /// „Focus: … ▸”: wyszarzone zdanie, taby z ✓, separator, „Clear Focus”.
  static func focusItem(_ title: String, tabs: [MenuTab], target: StatusMenuActions) -> NSMenuItem {
    let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    let sub = NSMenu()
    sub.autoenablesItems = false
    sub.addItem(info(StatusMenuLayout.focusLead))
    for t in tabs {
      let i = item(t.name.isEmpty ? "Tab" : t.name, #selector(StatusMenuActions.toggleFocusTab(_:)), target)
      i.representedObject = t.id
      i.state = t.focused ? .on : .off
      i.isEnabled = true
      sub.addItem(i)
    }
    sub.addItem(.separator())
    let clear = item(StatusMenuLayout.clearFocus, #selector(StatusMenuActions.clearFocus(_:)), target)
    clear.isEnabled = tabs.contains(where: \.focused)
    sub.addItem(clear)
    top.submenu = sub
    return top
  }

  /// FOLLOW §2.5: „Following: … ▸”: wyszarzone zdanie, pozycje z ✓ (śledzeni agenci i grupy bieżącego źródła),
  /// separator, „Unfollow All”.
  static func followingItem(_ title: String, items: [MenuTab], target: StatusMenuActions) -> NSMenuItem {
    let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    let sub = NSMenu()
    sub.autoenablesItems = false
    sub.addItem(info(WidgetFollowCopy.menuLead))
    for t in items {
      let i = item(t.name.isEmpty ? "Group" : t.name, #selector(StatusMenuActions.toggleFollow(_:)), target)
      i.representedObject = t.id
      i.state = t.focused ? .on : .off
      i.isEnabled = true
      sub.addItem(i)
    }
    sub.addItem(.separator())
    let clear = item(WidgetFollowCopy.unfollowAll, #selector(StatusMenuActions.unfollowAll(_:)), target)
    clear.isEnabled = items.contains(where: \.focused)
    sub.addItem(clear)
    top.submenu = sub
    return top
  }

  /// „Visible in the notch ▸”: sowa People i Twoje Maki z ✓ (widać przy wcięciu), klik przełącza; przy wyłączonym
  /// dodatku Other Macs pozycje Maków są wyszarzone, a pod nimi stoi jedno szare zdanie.
  static func notchItem(_ n: NotchMenu, target: StatusMenuActions) -> NSMenuItem {
    let top = NSMenuItem(title: NotchVisibilityCopy.menuTitle, action: nil, keyEquivalent: "")
    let sub = NSMenu()
    sub.autoenablesItems = false
    for e in n.items {
      let i = item(e.title, #selector(StatusMenuActions.toggleNotch(_:)), target)
      i.representedObject = NotchMenuTarget(e.target)
      i.state = e.checked ? .on : .off
      i.isEnabled = e.enabled
      sub.addItem(i)
    }
    if let note = n.note { sub.addItem(info(note)) }
    top.submenu = sub
    return top
  }

  /// Bursztynowa kropka 8 pt („czeka na ciebie” w całym produkcie).
  static let amberDot: NSImage = {
    let img = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
      NSColor(srgbRed: 0xf3 / 255.0, green: 0xbb / 255.0, blue: 0x52 / 255.0, alpha: 1).setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
      return true
    }
    img.isTemplate = false
    return img
  }()

  private static func dotted(_ i: NSMenuItem) -> NSMenuItem {
    i.image = amberDot
    return i
  }

  private static func setSubtitle(_ i: NSMenuItem, _ s: String) {
    if #available(macOS 14.4, *) { i.subtitle = s } else { i.toolTip = s }
  }

  private static func item(_ title: String, _ action: Selector, _ target: StatusMenuActions, key: String = "") -> NSMenuItem {
    let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
    if !key.isEmpty { i.keyEquivalentModifierMask = [.command] }
    i.target = target
    return i
  }

  /// Wiersz informacyjny (wyszarzony, bez akcji).
  static func info(_ title: String) -> NSMenuItem {
    let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    i.isEnabled = false
    return i
  }
}

// MARK: - Glauka: „Show Glauka” / „Hide Glauka” (autopilot etap 1, F2-APP, projekt §3)

/// Pozycja paska stanu dla pływającej Glauki: bez wcięcia (albo przy wyłączonym widgecie) to jedyna droga powrotu
/// schowanej sowy. Tytuł liczy się przy każdym otwarciu menu (`validateMenuItem`), więc pamięć menu (`shownEntries`)
/// go nie zamraża. Bez typów aplikacji: stan i akcję wpina `GlaukaPetController.install()` przez domknięcia.
final class GlaukaStatusToggle: NSObject, NSMenuItemValidation {
  static let shared = GlaukaStatusToggle()
  /// Postać włączona w Ustawieniach (nil = pozycji nie pokazujemy jako aktywnej).
  var available: () -> Bool = { false }
  var isHidden: () -> Bool = { false }
  var toggle: () -> Void = {}
  /// Skrót pokaż/schowaj do tytułu (np. „⌥G”); nil = wyłączony albo niezarejestrowany.
  var toggleKey: () -> String? = { nil }
  /// Wybór perspektywy z „Perspective ▸” (wpina pakiet 2A).
  var choose: (String) -> Void = { _ in }

  static func title(hidden: Bool, key: String? = nil) -> String { StatusMenuLayout.glaukaTitle(hidden: hidden, key: key) }
  @objc func choosePerspective(_ sender: NSMenuItem) { if let n = sender.representedObject as? String { choose(n) } }

  @objc func toggleGlauka(_ sender: Any?) { toggle() }
  @objc func openDesk(_ sender: Any?) { GalleryWindow.show() }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(openDesk(_:)) { return available() }
    if item.action == #selector(choosePerspective(_:)) { return true }
    item.title = GlaukaStatusToggle.title(hidden: isHidden(), key: toggleKey())
    return available()
  }
}

extension StatusMenuItems {
  /// „Show Glauka” / „Hide Glauka” (pozycja `.glauka` układu `StatusMenuLayout.entries`, zaraz pod dźwiękami).
  static func glauka() -> NSMenuItem {
    let t = GlaukaStatusToggle.shared
    let i = NSMenuItem(title: GlaukaStatusToggle.title(hidden: t.isHidden(), key: t.toggleKey()),
                       action: #selector(GlaukaStatusToggle.toggleGlauka(_:)), keyEquivalent: "")
    i.target = t
    if let img = symbol("bird") ?? symbol("eye") { i.image = img }
    return i
  }

  /// „Agent Gallery…” (Galeria 1A, było „Open Glauka's desk”): okno agentów, promptów, vaultu i wysłanych.
  static func glaukaDesk() -> NSMenuItem {
    let i = NSMenuItem(title: StatusMenuLayout.glaukaDesk, action: #selector(GlaukaStatusToggle.openDesk(_:)), keyEquivalent: "")
    i.target = GlaukaStatusToggle.shared
    if let img = symbol(StatusMenuEntry.glaukaDesk.symbol ?? "") { i.image = img }
    return i
  }
}
