// Ustawienia jako jedna kolumna: ekran listy sekcji i ekran otwartej sekcji w tym samym oknie, nawigacja jako czysta
// zmiana stanu (`SettingsState.apply`) i klawiatura okna (`SettingsKeys.route`). Klawisze idą prosto z okna
// (`SettingsPanelWindow.sendEvent`), nie przez fokus widoków SwiftUI: strzałki chodzą po wierszach, Enter otwiera sekcję
// albo uruchamia akcję wiersza, spacja przełącza, `esc` w sekcji wraca, na liście zamyka, w polu tekstu najpierw kończy
// edycję, ⌘W zamyka zawsze. Tab nie przenosi fokusu na przyciski (`esc` w nagłówku nie jest przyciskiem z fokusem).
// Podniesienie zaufania i usunięcie mają własne klawisze z ⌘ (`⌘↵`, `⌘⌫`); powtórzenie przytrzymanego klawisza
// niczego nie przełącza ani nie uruchamia. Fokus wiersza trzyma id wiersza: gdy wiersz z fokusem zniknie (wygasłe
// urządzenie), fokus staje na najbliższym, a `⌘↵` i `⌘⌫` czekają na następny ruch fokusu. Klawisze z ⌘ okno bierze
// już w `performKeyEquivalent`, zanim zobaczy je menu główne (Edit › Copy ⌘C, Window › Close ⌘W); pozycje menu
// „Copy” i „Close” trafiają w okno tą samą drogą. Bez typów aplikacji poza `Settings/` (uprzęże kompilują ten plik).
import AppKit
import MOCore
import SwiftUI

enum SettingsScreen: Equatable {
  case list, section
}

/// Arkusz potwierdzenia nad oknem (Remote access: włączenie, hasło, reset).
enum SettingsSheet: String, Equatable, Identifiable {
  case remoteEnable, remotePassword, remoteReset
  var id: String { rawValue }
}

/// Zmiana nawigacji i fokusu w oknie (bez zapisu ustawień).
enum SettingsNav: Equatable {
  case back
  case close
  /// Fokus na liście sekcji (bez otwierania).
  case focusSection(SettingsSection)
  /// Fokus na wierszu sekcji o zwykłych wierszach: indeks i id wiersza (nil = sam indeks).
  case focusRow(Int, id: String? = nil)
  /// Okno klasyczne: fokus na wierszu wskazanej sekcji strony (klik w kontrolkę wiersza, nagrywanie skrótu, zdanie
  /// pod wierszem). Strona pokazuje kilka sekcji naraz, a klawiatura i zdanie stanu idą za sekcją z fokusem.
  case focusIn(SettingsSection, row: Int, id: String?)
  /// Wiersz w edycji tekstu (`nil` kończy edycję).
  case edit(String?)
  /// Wiersz skrótu w nagrywaniu (`nil` kończy nagrywanie).
  case record(String?)
  /// Zdanie pod wierszem z fokusem (odmowa skrótu, wynik wykrycia adresu); `nil` zdejmuje.
  case note(String?)
  case sheet(SettingsSheet?)
}

extension SettingsState {
  /// Czysta zmiana stanu dla `SettingsNav` (skutki uboczne, np. zamknięcie okna, robi kontroler).
  mutating func apply(_ n: SettingsNav) {
    switch n {
    case .back:
      // Okno klasyczne nie ma ekranu listy: `esc` i „‹ Plugins” wracają z ustawień dodatku do listy dodatków.
      if classic {
        if pluginDetail != nil {
          pluginDetail = nil
          section = shown.first ?? section
        }
      } else {
        screen = .list
      }
      clearRowState()
    case .close: break
    case let .focusSection(s): if sections.contains(s) { section = s }
    case let .focusIn(s, i, id):
      if s != section { clearRowState() }
      section = s
      apply(.focusRow(i, id: id))
    case let .focusRow(i, id):
      let next = max(0, i)
      if next != row || id != rowId { editing = nil; recording = nil; note = nil }
      row = next
      rowId = id
    case let .edit(id): editing = id; recording = nil; note = nil
    case let .record(id): recording = id; editing = nil; note = nil
    case let .note(t): note = t
    case let .sheet(s): sheet = s
    }
  }

  /// Otwarcie sekcji (z listy albo z zewnątrz okna).
  mutating func open(_ s: SettingsSection) {
    if s != section || screen != .section { clearRowState() }
    section = s
    screen = .section
  }

  mutating func clearRowState() {
    row = 0
    rowId = nil
    editing = nil
    recording = nil
    note = nil
    sheet = nil
  }

  /// Wiersz z fokusem w `items`: po id; gdy wiersza z tym id już nie ma — najbliższy (dawny indeks) i `stale`
  /// (`⌘↵`, `⌘⌫` nie działają do następnego ruchu fokusu).
  func focus(in items: [SettingsItem]) -> (index: Int, stale: Bool) {
    guard !items.isEmpty else { return (0, false) }
    let near = min(max(0, row), items.count - 1)
    guard let id = rowId else { return (near, false) }
    if let i = items.firstIndex(where: { $0.id == id }) { return (i, false) }
    return (near, true)
  }

  /// Nagłówek okna: `settings` na liście, `settings › sekcja (› ekran)` w sekcji.
  var header: WindowHeader {
    guard screen == .section else { return WindowHeader(path: ["settings"]) }
    switch section {
    case .multiplayer:
      let t = multiplayer?.title ?? "Multiplayer"
      return WindowHeader(path: ["settings"] + t.components(separatedBy: " › "), value: multiplayer?.state ?? "")
    case .models:
      return WindowHeader(path: ["settings"] + models.title.components(separatedBy: " › "), value: models.titleValue ?? "")
    case .about:
      return WindowHeader(path: ["settings", section.listName], value: about?.titleRight ?? "")
    default:
      return WindowHeader(path: ["settings", section.listName], value: listValue(section))
    }
  }

  /// Wartość po prawej w wierszu listy (jedna, bieżąca).
  func listValue(_ s: SettingsSection) -> String {
    switch s {
    case .general: return language == "pl" ? "polski" : "english"
    case .glauka:
      guard widget.glaukaCharacter else { return "off" }
      return widget.toggleHotkey.map { "on · \($0.display)" } ?? "on"
    case .models: return models.snapshot?.conversation.model ?? ""
    case .customize: return customize.setting.title.lowercased()
    case .notifications:
      let ms = notifications.shown.minTurnMs
      return ms <= 0 ? NotificationsPane.anyTurn.lowercased() : "after \(NotificationRules.label(ms: ms))"
    case .voice:
      // Klucz zapisany, ale pęk kluczy odmówił odczytu: widać to już na liście (Glauka mówi wtedy głosem Maca).
      if voiceKey.key == .unreadable, voiceKey.cloudVoice, widget.replyVoice != .mac, widget.replyVoice != .off {
        return "key unreadable"
      }
      let rv = ReplyVoice.resolved(widget.replyVoice, hasKey: voiceKey.key.masked != nil, cloudVoice: voiceKey.cloudVoice)
      switch rv {
      case .cloud: return "ElevenLabs"
      case .mac: return "this Mac"
      case .off: return "off"
      }
    case .superagent: return superagent.settings?.mode.title.lowercased() ?? ""
    case .claude:
      if case let .status(t, _, _) = hooks.trailing { return t.lowercased() }
      return ""
    case .remote:
      for r in RemotePane.rows(remote) where r.id == "status" {
        if case let .status(t, _, _) = r.row.trailing { return t.lowercased() }
      }
      return ""
    case .multiplayer: return multiplayer?.state ?? ""
    case .module:
      let short = widget.appMode.short
      return short == "moduleONE" ? short : short.lowercased()
    case .plugins:
      let on = PluginID.allCases.filter { plugins[$0] == true }.count
      return on == 0 ? "off" : "\(on) on"
    case .about:
      let t = about?.titleRight ?? version
      return t.hasPrefix("modularOS ") ? String(t.dropFirst(10)) : t
    }
  }
}

/// Klawisz z okna, bez AppKit poza konstruktorem (uprzęże i testy budują go wprost).
struct SettingsKey: Equatable {
  enum Name: Equatable { case up, down, left, right, enter, space, escape, tab, delete, character(String) }
  var name: Name
  var command = false
  var shift = false
  var option = false
  var control = false
  var isRepeat = false
  var keyCode: UInt16 = 0
  var characters = ""

  init(_ name: Name, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false,
       isRepeat: Bool = false, keyCode: UInt16 = 0, characters: String = "") {
    self.name = name; self.command = command; self.shift = shift; self.option = option; self.control = control
    self.isRepeat = isRepeat; self.keyCode = keyCode; self.characters = characters
  }

  init?(_ e: NSEvent) {
    guard e.type == .keyDown else { return nil }
    let f = e.modifierFlags
    let chars = e.charactersIgnoringModifiers ?? ""
    let n: Name
    switch e.keyCode {
    case 126: n = .up
    case 125: n = .down
    case 123: n = .left
    case 124: n = .right
    case 36, 76: n = .enter
    case 49: n = .space
    case 53: n = .escape
    case 48: n = .tab
    case 51, 117: n = .delete
    default: n = .character(chars)
    }
    self.init(n, command: f.contains(.command), shift: f.contains(.shift), option: f.contains(.option),
              control: f.contains(.control), isRepeat: e.isARepeat, keyCode: e.keyCode, characters: e.characters ?? chars)
  }

  var isCloseWindow: Bool {
    if case let .character(c) = name { return command && !option && !control && c.lowercased() == "w" }
    return false
  }

  /// Ten sam klawisz jako zdarzenie Multiplayera / About (`MPKeyEvent`).
  var mp: MPKeyEvent {
    let c: Character
    switch name {
    case .up: c = "\u{F700}"
    case .down: c = "\u{F701}"
    case .left: c = "\u{F702}"
    case .right: c = "\u{F703}"
    case .enter: c = "\r"
    case .space: c = " "
    case .escape: c = "\u{1B}"
    case .tab: c = "\t"
    case .delete: c = "\u{7F}"
    case let .character(s): c = s.first ?? "\u{0}"
    }
    let chars: String
    if case let .character(s) = name { chars = characters.isEmpty ? s : characters } else { chars = String(c) }
    return MPKeyEvent.from(key: c, characters: chars, command: command, shift: shift, isRepeat: isRepeat)
  }

  var models: ModelsKey {
    guard !command, !option, !control else { return .other }
    switch name {
    case .up: return .up
    case .down: return .down
    case .left: return .left
    case .right: return .right
    case .enter: return .enter
    case .escape: return .escape
    default: return .other
    }
  }
}

enum SettingsKeys {
  /// Klawisz w oknie Ustawień; true = wzięty (nie idzie dalej). `editingText`: fokus stoi w polu tekstu (edytor
  /// pola AppKit), wtedy okno bierze tylko `esc` (koniec edycji) i ⌘W.
  static func route(_ k: SettingsKey, editingText: Bool, state s: SettingsState, actions a: SettingsActions) -> Bool {
    if k.isCloseWindow { a.nav(.close); return true }
    if s.sheet != nil { return false }
    if editingText || s.editing != nil {
      guard k.name == .escape else { return false }
      a.nav(.edit(nil))
      return true
    }
    if let id = s.recording { return record(k, id: id, state: s, actions: a) }
    switch s.screen {
    case .list: return list(k, state: s, actions: a)
    case .section: return section(k, state: s, actions: a)
    }
  }

  /// `esc` (klawisz albo klik w nagłówku): najpierw to, co sekcja robi z `esc` sama (zdjęcie zdania, wyjście
  /// z ekranu osoby, anulowanie resetu), potem powrót do listy; na liście zamknięcie okna.
  static func escape(state s: SettingsState, actions a: SettingsActions, isRepeat: Bool = false) {
    if s.sheet != nil { return }
    if s.editing != nil { a.nav(.edit(nil)); return }
    if s.recording != nil { a.nav(.record(nil)); return }
    guard s.screen == .section else { a.nav(.close); return }
    switch s.section {
    case .multiplayer:
      if !a.multiplayer.escape(SettingsKey(.escape, isRepeat: isRepeat).mp) { a.nav(.back) }
    case .models:
      if s.models.screen == .calls { a.models.key(.escape, isRepeat) } else { a.nav(.back) }
    case .about:
      guard let m = s.about else { a.nav(.back); return }
      let act = AboutPane.action(SettingsKey(.escape, isRepeat: isRepeat).mp, m)
      if act == nil || act == .close { a.nav(.back) } else if let act { a.about.perform(act) }
    default:
      if s.note != nil { a.nav(.note(nil)) } else { a.nav(.back) }
    }
  }

  /// Klik w nazwę w drodze nagłówka: `settings` wraca do listy, nazwa pośrednia cofa ekran sekcji o jeden poziom.
  /// Droga ma najwyżej trzy poziomy (`settings › sekcja › ekran`), więc nazwa pośrednia jest zawsze o jeden poziom
  /// wyżej; jeden `escape` na stanie sprzed kliknięcia jest dokładny. Głębsza droga wymagałaby świeżego stanu po każdym
  /// kroku, dlatego dalsze poziomy idą do listy (`settings`).
  static func path(_ index: Int, state s: SettingsState, actions a: SettingsActions) {
    let depth = s.header.path.count
    guard index < depth - 1 else { return }
    if index == 0 || depth - 1 - index > 1 { a.nav(.back); return }
    escape(state: s, actions: a)
  }

  /// Fokus listy o jeden wiersz (klik w `↑↓` w linii klawiszy idzie w dół).
  static func move(_ d: Int, state s: SettingsState, actions a: SettingsActions) {
    let all = s.sections
    guard !all.isEmpty else { return }
    let i = all.firstIndex(of: s.section) ?? 0
    a.nav(.focusSection(all[min(all.count - 1, max(0, i + d))]))
  }

  private static func list(_ k: SettingsKey, state s: SettingsState, actions a: SettingsActions) -> Bool {
    let all = s.sections
    let i = all.firstIndex(of: s.section) ?? 0
    switch k.name {
    case .up where !k.command: a.nav(.focusSection(all[max(0, i - 1)]))
    case .down where !k.command: a.nav(.focusSection(all[min(all.count - 1, i + 1)]))
    case .enter where !k.command && !k.isRepeat: a.select(all[i])
    case .escape where !k.isRepeat: a.nav(.close)
    case .tab, .space, .left, .right, .enter, .escape, .up, .down: break
    case .delete: break
    case .character: return false
    }
    return true
  }

  private static func section(_ k: SettingsKey, state s: SettingsState, actions a: SettingsActions) -> Bool {
    if k.name == .escape && !k.command {
      if !k.isRepeat { escape(state: s, actions: a) }
      return true
    }
    switch s.section {
    case .multiplayer:
      // `⌘.` w Multiplayerze zatrzymuje (jak w panelu); reszta drogą panelu.
      return a.multiplayer.key(k.mp) || !isPassThrough(k)
    case .models:
      let m = k.models
      if m != .other { a.models.key(m, k.isRepeat); return true }
      return !isPassThrough(k)
    case .about:
      guard let model = s.about else { return !isPassThrough(k) }
      if let act = AboutPane.action(k.mp, model) {
        if act != AboutAction.none { a.about.perform(act) }
        return true
      }
      return !isPassThrough(k)
    default:
      return rows(k, items: SettingsRows.items(s, a), state: s, actions: a)
    }
  }

  /// Klawisze sekcji o zwykłych wierszach.
  static func rows(_ k: SettingsKey, items: [SettingsItem], state s: SettingsState, actions a: SettingsActions) -> Bool {
    guard !items.isEmpty else { return !isPassThrough(k) }
    let (i, stale) = s.focus(in: items)
    let it = items[i]
    switch k.name {
    case .up where !k.command: let j = max(0, i - 1); a.nav(.focusRow(j, id: items[j].id)); return true
    case .down where !k.command: let j = min(items.count - 1, i + 1); a.nav(.focusRow(j, id: items[j].id)); return true
    case .tab: return true
    default: break
    }
    guard !k.isRepeat else { return !isPassThrough(k) }
    switch (k.name, k.command) {
    case (.space, false): it.space(a)
    case (.left, false): it.step(-1)
    case (.right, false): it.step(1)
    case (.enter, false) where !k.shift: it.enter(a)
    case (.enter, true): if !stale { it.runTrust() }
    case (.delete, true): if !stale { it.remove?.run() }
    case (.delete, false): if !stale, case .shortcut = it.kind { it.remove?.run() }
    case let (.character(c), true) where c.lowercased() == "c": it.copy?.run()
    default: return !isPassThrough(k)
    }
    return true
  }

  /// Skróty systemu i aplikacji z ⌘ (⌘Q, ⌘,) idą dalej.
  private static func isPassThrough(_ k: SettingsKey) -> Bool {
    if case .character = k.name { return k.command }
    return false
  }

  /// Nagrywanie skrótu Glauki: następne naciśnięcie z ⌥/⌃/⌘ zostaje skrótem; `esc` przerywa, Delete wyłącza.
  private static func record(_ k: SettingsKey, id: String, state s: SettingsState, actions a: SettingsActions) -> Bool {
    guard let it = SettingsRows.items(s, a).first(where: { $0.id == id }), case let .shortcut(_, _) = it.kind else {
      a.nav(.record(nil)); return true
    }
    if k.isRepeat { return true }
    switch k.name {
    case .escape: a.nav(.record(nil)); return true
    case .delete: it.setShortcut?(nil); a.nav(.record(nil)); return true
    default: break
    }
    let r = GlaukaShortcutKeys.record(keyCode: UInt32(k.keyCode), option: k.option, command: k.command, control: k.control,
                                      shift: k.shift)
    if case let .ok(hk) = r {
      if let why = it.reject?(hk) { a.nav(.note(why)); return true }
      it.setShortcut?(hk)
      a.nav(.record(nil))
    } else {
      a.nav(.note(GlaukaShortcutKeys.sentence(r)))
    }
    return true
  }
}

/// Okno, które przyjmuje klawiaturę: klawisze idą do `onKey` przed rozesłaniem po widokach; ⌘W i pozycja menu „Close”
/// zamykają okno. Domyślne okno (Set Up, przewodnik) jest bez paska i bez trzech przycisków; `classic` (Ustawienia) ma
/// standardowy pasek tytułu z czerwonym przyciskiem zamknięcia i zmienną wysokość przy stałej szerokości.
final class SettingsPanelWindow: NSWindow {
  var onKey: ((NSEvent) -> Bool)?
  /// Klawisz z okna bez zdarzenia (pozycje menu „Copy”); ustawia `install`.
  private var route: ((SettingsKey) -> Bool)?
  /// Okno ze standardowym paskiem tytułu (`classic`).
  private(set) var isClassic = false

  convenience init(frame: NSRect) {
    self.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isMovableByWindowBackground = true
    isReleasedWhenClosed = false
    appearance = NSAppearance(named: .darkAqua)
  }

  /// Klasyczne okno macOS: pasek tytułu (zlany z czernią treści) z czerwonym przyciskiem zamknięcia i minimalizacją, bez powiększania; szerokość
  /// stała, wysokość zmienna (treść przewija się w środku), najniżej `minHeight`.
  static func classic(size: NSSize, title: String, minHeight: CGFloat = 360) -> SettingsPanelWindow {
    let w = SettingsPanelWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
                                defer: false)
    w.isClassic = true
    w.title = title
    w.isReleasedWhenClosed = false
    w.appearance = NSAppearance(named: .darkAqua)
    w.backgroundColor = NSColor(cgColor: WindowTokens.Classic.fill.cg()) ?? .windowBackgroundColor
    // Pasek tytułu zlany z treścią: ta sama czerń, bez systemowej szarości nad oknem.
    w.titlebarAppearsTransparent = true
    w.contentMinSize = NSSize(width: size.width, height: min(minHeight, size.height))
    w.contentMaxSize = NSSize(width: size.width, height: 10_000)
    w.standardWindowButton(.zoomButton)?.isEnabled = false
    w.tabbingMode = .disallowed
    return w
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }

  override func sendEvent(_ e: NSEvent) {
    // Z arkuszem (potwierdzenie Remove) klawisze należą do arkusza: skróty okna nie działają pod nim.
    if e.type == .keyDown, attachedSheet == nil, let onKey, onKey(e) { return }
    super.sendEvent(e)
  }

  /// Klawisze z ⌘ (`⌘↵`, `⌘⌫`, `⌘C`, ⌘W) okno bierze, zanim menu główne zobaczy swoje skróty; czego okno nie bierze
  /// (⌘Q, ⌘, i w polu tekstu ⌘C/⌘V), idzie dalej do widoków i menu.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    if attachedSheet == nil, let k = SettingsKey(e), k.command, let onKey, onKey(e) { return true }
    return super.performKeyEquivalent(with: e)
  }

  override func performClose(_ sender: Any?) { close() }

  /// Edit › Copy: kopiowanie wiersza z fokusem (adres, komenda) tą samą drogą co `⌘C`; w polu tekstu kopiuje pole
  /// (edytor pola stoi przed oknem w łańcuchu odpowiedzi).
  @objc func copy(_ sender: Any?) {
    _ = route?(SettingsKey(.character("c"), command: true, characters: "c"))
  }

  override func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(performClose(_:)) { return true }
    if item.action == #selector(copy(_:)) { return route != nil }
    return super.validateMenuItem(item)
  }

  /// Klawiatura okna: ta sama droga dla aplikacji i uprzęży.
  func install(state: @escaping () -> SettingsState, actions: @escaping () -> SettingsActions) {
    install { k, editing in SettingsKeys.route(k, editingText: editing, state: state(), actions: actions()) }
  }

  /// Klawiatura okna z własną trasą (okno Set Up): klawisz i to, czy fokus ma pole tekstu.
  func install(route r: @escaping (SettingsKey, Bool) -> Bool) {
    route = { [weak self] k in r(k, self?.firstResponder is NSText) }
    onKey = { [weak self] e in
      guard let k = SettingsKey(e) else { return false }
      return self?.route?(k) ?? false
    }
  }
}
