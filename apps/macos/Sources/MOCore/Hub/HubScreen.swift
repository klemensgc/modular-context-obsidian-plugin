// Onboarding 2, pakiet A: jeden opis ekranu okna „Set Up” dla wszystkich kroków (projekt.md §4–§6, makiety 1.x–6.x).
// Każdy krok składa `HubScreen` ze stanu (czysta funkcja, testowalna); aplikacja rysuje go jednym widokiem
// (`HubView`), uprząż zrzutów — tym samym widokiem bez usługi. Akcje wracają do kontrolera jako `HubAction`.
import Foundation

public enum HubAction: Equatable, Sendable, Hashable {
  // wspólne
  case next, doneForNow, skip, notNow, close, goTo(HubStepID)
  // Glauka
  case showGlauka, changeShortcuts, glaukaSettings, restartApp
  // Learn
  case learnStart, allowRead, openProjects, projectsDone, toggleProject(String), allProjectsOff, chooseScope(LearnScope)
  case build, stop, continueReading, deleteRead, deleteAll, openVault, seePrompts, checkAgain, tryAgain, openTerminal
  case openNotesTerminal, copyNotesCommand
  // doradcy
  case toggleAdvisor(String, Bool), addFolder, showDrum, openGallery
  // opcjonalne
  case notForMe(HubStepID), openRemote, openSecrets, chooseObsidianVault, addToObsidian, startVaultFromMaterial
  // This Mac
  case restartService, undoHooks, uninstall, details, copyReport, checkThisMac, checkUpdates, installClaude
  // What's new; `telemetrySettings`: wiersz informacji o raportach prowadzi do Settings › About
  case gotIt, telemetrySettings
  // lista „Get started”: instalacja w aplikacji, przerwanie instalacji, strona pobierania jako zapas po błędzie
  // instalatora, „Skip” pozycji (zostaje na liście, nie jest zrobiona), Tailscale otwarty do zgody albo logowania,
  // powrót do listy, Settings › Plugins przy wyłączonym dodatku
  case installObsidian, installTailscale, cancelInstall(HubStepID), downloadPage(HubStepID), skipItem(HubStepID)
  case openTailscale, showList, openPlugins
}

/// Waga przycisku w wierszu (szlif 5: naprawa w wierszu jako główna akcja).
public enum HubButtonRole: String, Equatable, Sendable { case primary, secondary, quiet }

public struct HubButton: Equatable, Sendable, Identifiable {
  public var label: String
  public var action: HubAction
  public var enabled: Bool
  /// nil = domyślnie dla miejsca (wiersz: obrys).
  public var role: HubButtonRole?
  public var id: String { label }
  public init(_ label: String, _ action: HubAction, enabled: Bool = true, role: HubButtonRole? = nil) {
    self.label = label; self.action = action; self.enabled = enabled; self.role = role
  }
  /// Szlif 13: strzałka tylko przy przyciskach prowadzących do następnego kroku.
  public var arrow: Bool {
    switch action {
    case .next, .goTo: return true
    default: return false
    }
  }
}

/// Waga tytułu wiersza (szlif 13: w wyniku 3.6 pierwsza linia półgruba, tytuły notatek zwykłe).
public enum HubWeight: String, Equatable, Sendable { case regular, medium, semibold }

/// Znak przy komunikacie (szlif 11): bursztynowa kropka tylko przy błędzie albo ostrzeżeniu.
public enum HubNoticeMark: String, Equatable, Sendable { case warning, empty, none }

/// Znak stanu (legenda makiet): puste kółko, łuk w toku, znaczek, kreska, bursztynowa kropka, szara kropka, nowe.
public enum HubMark: String, Equatable, Sendable {
  case todo, progress, done, skipped, attention, off, new
}

public struct HubTableRow: Equatable, Sendable, Identifiable {
  public var label: String
  public var value: String
  public var sub: String?
  public var link: HubButton?
  public var id: String { label }
  public init(_ label: String, _ value: String, sub: String? = nil, link: HubButton? = nil) {
    self.label = label; self.value = value; self.sub = sub; self.link = link
  }
}

public struct HubItem: Equatable, Sendable, Identifiable {
  public var title: String
  public var text: String?
  /// Szary dopisek po prawej („No permission needed”, „Allowed”, „12 prompts · 2 h ago”).
  public var trailing: String?
  public var mark: HubMark?
  public var toggle: Bool?
  public var toggleAction: HubAction?
  public var button: HubButton?
  public var dimmed: Bool
  public var tag: String?
  /// Zielony dopisek po prawej („No permission needed”, „Used”, „Allowed”).
  public var trailingOK: Bool
  /// Portret doradcy 28 pt (szlif 6), z tego samego źródła co bęben.
  public var advisor: Advisor?
  /// Numer zamiast znaku stanu (szlif 13: „Try this now” 1–5).
  public var number: Int?
  public var weight: HubWeight
  public var id: String { title + (tag ?? "") }
  public init(_ title: String, text: String? = nil, trailing: String? = nil, mark: HubMark? = nil, toggle: Bool? = nil,
              toggleAction: HubAction? = nil, button: HubButton? = nil, dimmed: Bool = false, tag: String? = nil,
              trailingOK: Bool = false, advisor: Advisor? = nil, number: Int? = nil, weight: HubWeight = .medium) {
    self.title = title; self.text = text; self.trailing = trailing; self.mark = mark; self.toggle = toggle
    self.toggleAction = toggleAction; self.button = button; self.dimmed = dimmed; self.tag = tag
    self.trailingOK = trailingOK; self.advisor = advisor; self.number = number; self.weight = weight
  }
}

public struct HubChoice: Equatable, Sendable, Identifiable {
  public var title: String
  public var text: String
  public var selected: Bool
  public var action: HubAction
  public var id: String { title }
  public init(_ title: String, _ text: String, selected: Bool, action: HubAction) {
    self.title = title; self.text = text; self.selected = selected; self.action = action
  }
}

public enum HubBlock: Equatable, Sendable {
  case table([HubTableRow])
  case items(header: String?, [HubItem])
  case progress(label: String, done: Int, total: Int)
  case note(String)
  /// Komunikat w karcie z bursztynową kropką (błąd albo ostrzeżenie).
  case message(String)
  /// Komunikat w karcie bez alarmu: puste kółko („Nothing to read yet”, „Skipped”) albo bez znaku (szlif 11).
  case notice(String, HubNoticeMark)
  /// Nieruchoma miniatura bębna 96 pt z Glauką i włączonymi doradcami (szlif 6).
  case drum([Advisor], HubItem)
  case box(title: String, text: String, choices: [HubChoice])
  /// Pole z poleceniem (wpisanie w Terminalu, przykład dla Glauki).
  case example(label: String, text: String)
}

public struct HubScreen: Equatable, Sendable {
  public var title: String
  public var badge: String?
  /// Plakietka bursztynowa („Experimental · off”, szlif 9).
  public var badgeAmber = false
  /// Sowa 44 pt przy tytule (szlif 7).
  public var owl = false
  public var lead: String?
  public var blocks: [HubBlock]
  public var primary: HubButton?
  public var secondary: [HubButton]
  public var links: [HubButton]
  public var small: String?

  public init(title: String, badge: String? = nil, lead: String? = nil, blocks: [HubBlock] = [], primary: HubButton? = nil,
              secondary: [HubButton] = [], links: [HubButton] = [], small: String? = nil) {
    self.title = title; self.badge = badge; self.lead = lead; self.blocks = blocks; self.primary = primary
    self.secondary = secondary; self.links = links; self.small = small
  }

  /// Wszystkie teksty ekranu (testy: brak treści promptów, brak starych nazw).
  public var allText: [String] {
    var t = [title] + [badge, lead, small].compactMap { $0 }
    for b in blocks {
      switch b {
      case let .table(rows): for r in rows { t += [r.label, r.value] + [r.sub, r.link?.label].compactMap { $0 } }
      case let .items(h, items):
        if let h { t.append(h) }
        for i in items { t += [i.title] + [i.text, i.trailing, i.button?.label, i.tag].compactMap { $0 } }
      case let .progress(l, _, _): t.append(l)
      case let .note(s), let .message(s), let .notice(s, _): t.append(s)
      case let .drum(a, i): t += a.map(\.name) + [i.title] + [i.text, i.button?.label].compactMap { $0 }
      case let .box(ti, tx, ch): t += [ti, tx] + ch.flatMap { [$0.title, $0.text] }
      case let .example(l, tx): t += [l, tx]
      }
    }
    t += ([primary].compactMap { $0 } + secondary + links).map(\.label)
    return t
  }

  /// Wszystkie przyciski (bez przełączników).
  public var buttons: [HubButton] {
    var b = [primary].compactMap { $0 } + secondary + links
    for bl in blocks {
      if case let .items(_, items) = bl { b += items.compactMap(\.button) }
      if case let .drum(_, i) = bl, let x = i.button { b.append(x) }
      if case let .table(rows) = bl { b += rows.compactMap(\.link) }
    }
    return b
  }
}
