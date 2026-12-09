// Sekcje Ustawień o zwykłych wierszach (general, Glauka, customize, notifications, voice, superagent, Claude Code,
// remote access, mode & device) jako dane: wiersz 22 pt z nazwą i jedną bieżącą wartością po prawej, pomoc wiersza
// z fokusem pod listą i klawisze wiersza w jednej linii na dole okna. Te same akcje co dawne przełączniki, segmenty
// i przyciski (`SettingsActions`); budowa jest czysta (stan + akcje → wiersze), więc klawiatura okna
// (`SettingsKeys.rows`) i widok (`SettingsRowsView`) widzą te same wiersze.
// Gesty: spacja przełącza i zmienia wybór, ←→ zmienia wybór, Enter uruchamia akcję wiersza albo zaczyna edycję,
// `⌘↵` podnosi zaufanie (Allow urządzenia, tryb wysyłki „autopilot”, wyłączenie „private network only”, zdjęcie
// blokady logowania), `⌘⌫` usuwa albo odmawia, `⌘C` kopiuje. Opcja
// wyboru, która podnosi zaufanie, nie leży na drodze spacji i ←→: ustawia ją tylko `⌘↵` albo klik w jej słowo.
// Wiersz, którego `⌘↵` wymaga porównania słów, pokazuje je w całości w swojej pomocy; bez nich `⌘↵` nic nie robi.
// Pierwszy klik stawia fokus, drugi robi to samo co spacja albo Enter. Teksty po angielsku.
// Okno klasyczne rysuje te same wiersze myszą (`SettingsItem.control` i `buttons`): przełącznik, menu wyboru, pole
// z „Save”, przyciski akcji, podniesienia zaufania, usunięcia i kopiowania. Te same domknięcia co klawisze, więc
// podniesienie zaufania dalej nigdy nie leży na samym przełączniku ani na samym wyborze.
import AppKit
import MOCore
import SwiftUI

/// Akcja pod klawiszem wiersza (słowo w linii klawiszy).
struct SettingsAct {
  var word: String
  var run: () -> Void
  init(_ word: String, _ run: @escaping () -> Void) { self.word = word; self.run = run }
}

struct SettingsOption: Equatable {
  var id: String
  var word: String
  var enabled = true
  /// Podniesienie zaufania: spacja i ←→ ją omijają (ustawia ją `⌘↵` wiersza albo klik w słowo).
  var needsTrust = false
}

/// Wynik zapisu pola z przyciskiem „Save” (`SettingsItem.commit`).
enum SettingsSaveResult: Equatable {
  /// Zapisane; wartość po normalizacji (pole ją pokazuje).
  case saved(String)
  /// Zła wartość: wiersz pokazuje zdanie reguły, wpis zostaje w polu.
  case invalid
  /// Usługa nie odpowiedziała albo odmówiła inaczej niż złą wartością: wiersz pokazuje `SettingsRows.notSaved`,
  /// wpis zostaje w polu.
  case failed
  /// Zapis poszedł, a wynik pokazuje sam wiersz (klucz: maska klucza albo zdanie odmowy zamiast pola).
  case shownByRow
}

struct SettingsItem {
  enum Kind {
    case toggle(Bool)
    case choice([SettingsOption], selected: String)
    case action
    /// Pole tekstu (bieżąca wartość do edycji).
    case text(String)
    /// Pole klucza: wartość nigdy nie wraca do widoku.
    case secret
    /// Skrót Glauki: bieżący i domyślny.
    case shortcut(GlaukaHotkey?, GlaukaHotkey)
    case info
  }

  var id: String
  var label: String
  var value: String = ""
  var valueTone: MPTone = .tx2
  var help: [AboutHelpLine] = []
  var enabled = true
  var kind: Kind
  var set: ((Bool) -> Void)?
  var choose: ((String) -> Void)?
  /// `↵`.
  var run: SettingsAct?
  /// `⌘↵`: podniesienie zaufania, nigdy samym Enterem.
  var trust: SettingsAct?
  /// Słowa, które człowiek porównuje przed `⌘↵` (urządzenie w remote access); `⌘↵` działa tylko, gdy stoją w całości
  /// w pomocy wiersza (pomoc pokazuje wiersz z fokusem, zawsze bez ucięcia).
  var trustWords: String?
  /// `⌘⌫` (przy skrócie samo `⌫`): usunięcie, odmowa, wyłączenie.
  var remove: SettingsAct?
  /// `⌘C`.
  var copy: SettingsAct?
  /// Przełącznik ochrony: spacja i drugi klik tylko go włączają. Wyłączenie obniża ochronę, więc idzie przez `trust`
  /// (`⌘↵` albo klik w słowo w linii klawiszy), a skutek stoi w pomocy wiersza.
  var offByTrust = false
  /// Zapis pola (przycisk „Save” albo Enter): wynik idzie do `done` dokładnie raz, od razu (zapis lokalny) albo po
  /// odpowiedzi usługi. Pole pokazuje „Saving…” do wyniku i „Saved” po zapisie; odmowę i niezapisanie opisuje wiersz.
  var commit: ((String, @escaping (SettingsSaveResult) -> Void) -> Void)?
  var placeholder = ""
  var setShortcut: ((GlaukaHotkey?) -> Void)?
  var reject: ((GlaukaHotkey) -> String?)?
  /// Znaczek przy nazwie (Plugins: „beta”).
  var badge: String?
  /// Prawdziwa grafika sowy przy nazwie (Plugins › Glauka).
  var owl = false
  /// „Settings” włączonego dodatku (Plugins): ustawienia dodatku w obszarze treści albo jego okno.
  var detail: SettingsAct?

  init(_ id: String, _ label: String, _ kind: Kind) { self.id = id; self.label = label; self.kind = kind }

  var on: Bool { if case let .toggle(v) = kind { return v }; return false }

  /// `⌘↵` gotowe: jest akcja zaufania, a słowa do porównania (gdy wiersz ich wymaga) stoją w całości w pomocy.
  var trustReady: Bool {
    guard enabled, trust != nil else { return false }
    guard let w = trustWords else { return true }
    let words = w.trimmingCharacters(in: .whitespaces)
    return !words.isEmpty && help.contains { $0.text.contains(words) }
  }

  /// `⌘↵` (klawisz i pozycja linii klawiszy).
  func runTrust() { if trustReady { trust?.run() } }

  /// Spacja: przełącznik, następna opcja, skrót domyślny przy braku skrótu.
  func space(_ a: SettingsActions) {
    guard enabled else { return }
    switch kind {
    case let .toggle(v):
      if v && offByTrust { return }
      set?(!v)
    case .choice: step(1)
    case let .shortcut(cur, def) where cur == nil:
      if let why = reject?(def) { a.nav(.note(why)) } else { setShortcut?(def) }
    default: break
    }
  }

  /// ←→: sąsiednia czynna opcja wyboru (opcję podnoszącą zaufanie omija).
  func step(_ d: Int) {
    guard enabled, case let .choice(opts, sel) = kind, !opts.isEmpty else { return }
    let i = opts.firstIndex { $0.id == sel } ?? (d > 0 ? -1 : opts.count)
    var j = i + d
    while j >= 0 && j < opts.count {
      if opts[j].enabled && !opts[j].needsTrust { choose?(opts[j].id); return }
      j += d
    }
  }

  /// Enter: akcja wiersza, edycja pola, nagrywanie skrótu.
  func enter(_ a: SettingsActions) {
    guard enabled else { return }
    switch kind {
    case .text, .secret:
      if commit != nil { a.nav(.edit(id)) } else { run?.run() }
    case .shortcut: a.nav(.record(id))
    case .toggle, .choice, .info: break
    case .action: run?.run()
    }
  }

  /// Drugi klik w wiersz z fokusem: to samo co spacja albo Enter.
  func tap(_ a: SettingsActions) {
    switch kind {
    case .toggle, .choice: space(a)
    case .shortcut: enter(a)
    default: enter(a)
    }
  }

  /// Linia klawiszy wiersza z fokusem; `stale`: wiersza z fokusem już nie ma (fokus na najbliższym), więc bez `⌘↵`
  /// i `⌘⌫` do następnego ruchu.
  func keys(editing: Bool, recording: Bool, stale: Bool = false) -> [GlaukaSurface.Key] {
    if editing { return [GlaukaSurface.Key("↵", "save")] }
    if recording { return [GlaukaSurface.Key("", "type a shortcut"), GlaukaSurface.Key("⌫", "off")] }
    var k = [GlaukaSurface.Key("↑↓", "row")]
    guard enabled else { return k }
    switch kind {
    case let .toggle(v): if !(v && offByTrust) { k.append(GlaukaSurface.Key("space", v ? "turn off" : "turn on")) }
    case .choice: k.append(GlaukaSurface.Key("←→", "change"))
    case .text: if commit != nil { k.append(GlaukaSurface.Key("↵", "edit")) }
    case .secret: if commit != nil { k.append(GlaukaSurface.Key("↵", "paste key")) }
    case let .shortcut(cur, def):
      k.append(GlaukaSurface.Key("↵", "record"))
      k.append(cur == nil ? GlaukaSurface.Key("space", def.display) : GlaukaSurface.Key("⌫", "off"))
    case .action, .info: break
    }
    if let r = run, !isEditable { k.append(GlaukaSurface.Key("↵", r.word)) }
    if let t = trust, trustReady, !stale { k.append(GlaukaSurface.Key("⌘↵", t.word)) }
    if let r = remove, !isShortcut, !stale { k.append(GlaukaSurface.Key("⌘⌫", r.word)) }
    if let c = copy { k.append(GlaukaSurface.Key("⌘C", c.word)) }
    return k
  }

  private var isEditable: Bool {
    switch kind { case .text, .secret: return commit != nil; default: return false }
  }
  private var isShortcut: Bool { if case .shortcut = kind { return true }; return false }
}

/// Przycisk wiersza w oknie klasycznym: słowo (pierwsza litera wielka) i akcja.
struct SettingsButton {
  /// `quiet`: sam tekst (przycisk „Settings” włączonego dodatku).
  enum Role { case primary, secondary, quiet }
  var word: String
  var role: Role = .secondary
  var run: () -> Void

  init(_ word: String, role: Role = .secondary, _ run: @escaping () -> Void) {
    self.word = SettingsButton.title(word)
    self.role = role
    self.run = run
  }

  /// „turn off” → „Turn off” (słowa wierszy są pisane małą literą dla linii klawiszy).
  static func title(_ w: String) -> String { w.prefix(1).uppercased() + w.dropFirst() }
}

extension SettingsItem {
  /// Kontrolka po prawej w oknie klasycznym.
  enum Control: Equatable {
    case toggle(Bool)
    /// Menu wyboru bez opcji podnoszącej zaufanie (tę ustawia osobny przycisk `trust`).
    case menu([SettingsOption], selected: String)
    /// Pole tekstu albo klucza z przyciskiem „Save” (`commit`).
    case field(secret: Bool, initial: String)
    /// Sama wartość (stan, maska klucza, bieżący skrót).
    case value(String)
    case none
  }

  var control: Control {
    switch kind {
    case let .toggle(v):
      // Przełącznik ochrony (`offByTrust`) pokazuje stan, ale go nie obniża: jego `set` przyjmuje tylko włączenie,
      // a wyłączenie robi osobny przycisk (`trust`) ze skutkiem w opisie wiersza.
      return .toggle(v)
    case let .choice(opts, sel):
      return .menu(opts.filter { !$0.needsTrust || $0.id == sel }, selected: sel)
    case let .text(v): return commit != nil ? .field(secret: false, initial: v) : .value(value)
    case .secret: return commit != nil ? .field(secret: true, initial: "") : .value(value)
    case .shortcut, .action, .info: return value.isEmpty || value == "›" ? .none : .value(value)
    }
  }

  /// Przyciski wiersza w oknie klasycznym, w kolejności rysowania: akcja wiersza, nagrywanie skrótu, podniesienie
  /// zaufania (tylko gdy gotowe, ze słowami do porównania w opisie), usunięcie, kopiowanie, ustawienia dodatku.
  /// `recording`: ten wiersz nagrywa skrót; `record` zaczyna nagrywanie (fokus na wierszu + `.record`).
  func buttons(_ a: SettingsActions, recording: Bool = false, record: @escaping () -> Void = {}) -> [SettingsButton] {
    var out: [SettingsButton] = []
    guard enabled else { return detail.map { [SettingsButton($0.word, role: .quiet, $0.run)] } ?? [] }
    switch kind {
    case .action, .info:
      if let r = run { out.append(SettingsButton(r.word, r.run)) }
    case let .shortcut(cur, def):
      out.append(SettingsButton(recording ? "press keys…" : "record", record))
      if cur == nil {
        out.append(SettingsButton("use \(def.display)") { self.space(a) })
      }
    case .choice, .toggle, .text, .secret:
      if let r = run, commit == nil, !isToggleOrChoice { out.append(SettingsButton(r.word, r.run)) }
    }
    if let t = trust, trustReady { out.append(SettingsButton(t.word) { self.runTrust() }) }
    if let r = remove { out.append(SettingsButton(r.word, r.run)) }
    if let c = copy { out.append(SettingsButton(c.word, c.run)) }
    if let d = detail { out.append(SettingsButton(d.word, role: .quiet, d.run)) }
    return out
  }

  private var isToggleOrChoice: Bool {
    switch kind { case .toggle, .choice: return true; default: return false }
  }
}

/// Treść sekcji: zdania nad wierszami, wiersze, zdania pod pomocą.
struct SettingsRowsModel {
  var lead: [AboutHelpLine] = []
  var items: [SettingsItem] = []
  var notes: [AboutHelpLine] = []
}

enum SettingsRows {
  static func items(_ s: SettingsState, _ a: SettingsActions) -> [SettingsItem] { model(s, a).items }

  /// Wiersze sekcji; w oknie klasycznym teksty mówią „superagent” zamiast imienia persony (`SettingsWording`).
  static func model(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let m = sectionModel(s, a)
    return s.classic ? worded(m) : m
  }

  /// Wiersz dodatku Glauka w Plugins.
  static let glaukaPluginRow = "plugin:\(PluginID.glauka.rawValue)"

  /// `SettingsWording` na zdaniach strony, nazwach i opisach wierszy, słowach opcji i przycisków.
  static func worded(_ m: SettingsRowsModel) -> SettingsRowsModel {
    func lines(_ l: [AboutHelpLine]) -> [AboutHelpLine] { l.map { AboutHelpLine(SettingsWording.sentence($0.text), $0.tone) } }
    func act(_ x: SettingsAct?) -> SettingsAct? { x.map { SettingsAct(SettingsWording.sentence($0.word), $0.run) } }
    var out = m
    out.lead = lines(m.lead)
    out.notes = lines(m.notes)
    out.items = m.items.map { it in
      var w = it
      // Nazwa dodatku Glauka zostaje: w Plugins to nazwa dodatku, nie superagenta (ten działa bez niej).
      w.label = it.id == glaukaPluginRow ? it.label : SettingsWording.title(it.label)
      w.value = SettingsWording.sentence(it.value)
      w.help = lines(it.help)
      if case let .choice(opts, sel) = it.kind {
        w.kind = .choice(opts.map { var o = $0; o.word = SettingsWording.sentence(o.word); return o }, selected: sel)
      }
      w.run = act(it.run)
      w.trust = act(it.trust)
      w.remove = act(it.remove)
      w.copy = act(it.copy)
      w.detail = act(it.detail)
      return w
    }
    return out
  }

  static func sectionModel(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    switch s.section {
    case .general: return general(s, a)
    case .glauka: return glauka(s, a)
    case .customize: return customize(s, a)
    case .notifications: return notifications(s, a)
    case .voice: return voice(s, a)
    case .superagent: return superagent(s, a)
    case .claude: return claude(s, a)
    case .remote: return remote(s, a)
    case .module: return module(s, a)
    case .plugins: return plugins(s, a)
    case .models: return s.classic ? models(s, a) : SettingsRowsModel()
    case .multiplayer, .about: return SettingsRowsModel()
    }
  }

  // MARK: Models (okno klasyczne)

  static let modelsTitles = ["conversation model", "conversation effort", "reading model", "reading effort"]

  /// Models w oknie klasycznym: model i wysiłek obu grup jako listy wyboru (zdanie pomocy każdego wiersza z modelu
  /// `ModelsPane` z fokusem na nim), „Calls today” z „Details”; ekran licznika jako wiersze z wartościami. Wybór idzie
  /// tą samą drogą co klik w słowo w kolumnie: fokus wiersza, potem `pick`.
  static func models(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let pane = s.models
    var m = SettingsRowsModel()
    if pane.screen == .calls {
      let c = pane.snapshot?.calls
      m.items = ModelsPane.categories.map { k in
        info("calls:\(k.key)", k.label, value: String(c?.categories[k.key] ?? 0), help: [AboutHelpLine(k.help)])
      }
      m.items.append(info("calls:hour", "this hour", value: c.map { "\($0.hour) of \($0.limit)" } ?? "–",
                          help: [AboutHelpLine(ModelsPane.hourHelp)]))
      m.items.append(info("calls:day", "daily budget", value: c.map { "\($0.day) of \($0.dayLimit)" } ?? "–",
                          help: [AboutHelpLine(ModelsPane.budgetHelp)]))
      if let n = pane.limitNotice { m.notes.append(AboutHelpLine(n, .amber)) }
      return m
    }
    for (i, title) in modelsTitles.enumerated() {
      var p = pane
      _ = p.tapRow(i)
      let h = p.help
      let opts = (h?.options ?? []).map { SettingsOption(id: $0.word, word: $0.word) }
      let sel = h?.options.first { $0.current }?.word ?? ""
      let it = choice("models:\(i)", title, opts, selected: sel, help: h.map { [AboutHelpLine($0.text)] } ?? [],
                      enabled: !(h?.dimmed ?? true) && !opts.isEmpty) { w in
        a.models.tapRow(i)
        a.models.pick(w)
      }
      m.items.append(it)
    }
    let calls = pane.snapshot?.calls
    let callsHelp = "Model calls the superagent made since 05:00, on your Claude account."
    m.items.append(action("models:calls", "calls today", value: calls.map { "\($0.day) of \($0.dayLimit)" } ?? "–",
                          help: [AboutHelpLine(callsHelp)], enabled: calls != nil,
                          SettingsAct("details") { a.models.tapRow(ModelsPane.Row.callsToday.rawValue) }))
    if let f = pane.failure { m.notes.append(AboutHelpLine(f, .red)) }
    if let n = pane.staleNotice { m.notes.append(AboutHelpLine(n, .amber)) }
    if let n = pane.limitNotice { m.notes.append(AboutHelpLine(n, .amber)) }
    return m
  }

  // MARK: Plugins

  static let pluginsLead = "Extras you can turn on. modularOS works without them."

  /// Dodatki z ustawieniami: sekcje w obszarze treści albo własne okno (Secrets, Agent Gallery).
  static func hasSettings(_ id: PluginID) -> Bool {
    !SettingsState.detailSections(id).isEmpty || id == .secrets || id == .gallery
  }

  /// Kolejność listy Plugins w oknie klasycznym. „Other Macs” (znaki Twoich Maków przy wcięciu) stoi zaraz pod
  /// Multiplayerem, bo działa tylko między Makami sparowanymi tam. Glauka stoi na końcu zawsze, także wyłączona: to jej
  /// jedyne wejście, a włącza ją kliknięcie człowieka w przełącznik.
  static let pluginOrder: [PluginID] = [.multiplayer, .otherMacs, .codex, .phone, .voice, .dictation, .gallery, .obsidian,
                                        .secrets, .glauka]

  /// Wiersze Plugins w kolejności `pluginOrder`.
  static func pluginIds(_ s: SettingsState) -> [PluginID] { pluginOrder }

  /// Zakładka Plugins: dodatki w kolejności `pluginOrder`. Przełącznik zapisuje od razu; dodatek niedostępny
  /// ma wiersz wygaszony z opisem, dlaczego; włączony dodatek z ustawieniami ma przycisk „Settings”.
  static func plugins(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let items: [SettingsItem] = pluginIds(s).map { id in
      let info = Plugins.info(id)
      let on = s.plugins[id] ?? false
      let available = s.pluginAvailable[id] ?? info.available
      var help = info.help
      if id == .codex { help += available ? " Found on this Mac." : " Codex is not on this Mac yet." }
      var it = toggle("plugin:\(id.rawValue)", info.title, on, help: help, enabled: available) { a.setPlugin(id, $0) }
      it.badge = info.beta ? "beta" : nil
      it.owl = id == .glauka
      if on, available, hasSettings(id) { it.detail = SettingsAct("settings") { a.openPlugin(id) } }
      return it
    }
    return SettingsRowsModel(lead: [AboutHelpLine(pluginsLead)], items: items)
  }

  // MARK: klocki

  static func toggle(_ id: String, _ label: String, _ on: Bool, help: String, enabled: Bool = true,
                     _ set: @escaping (Bool) -> Void) -> SettingsItem {
    var it = SettingsItem(id, label, .toggle(on))
    it.value = on ? "on" : "off"
    it.valueTone = on ? .tx2 : .dim
    it.help = [AboutHelpLine(help)]
    it.enabled = enabled
    it.set = set
    return it
  }

  static func choice(_ id: String, _ label: String, _ options: [SettingsOption], selected: String, help: [AboutHelpLine],
                     enabled: Bool = true, _ choose: @escaping (String) -> Void) -> SettingsItem {
    var it = SettingsItem(id, label, .choice(options, selected: selected))
    it.value = options.first { $0.id == selected }?.word ?? ""
    it.help = help
    it.enabled = enabled
    it.choose = choose
    return it
  }

  static func action(_ id: String, _ label: String, value: String = "", help: [AboutHelpLine] = [], enabled: Bool = true,
                     _ run: SettingsAct?) -> SettingsItem {
    var it = SettingsItem(id, label, .action)
    it.value = value
    it.help = help
    it.enabled = enabled
    it.run = run
    return it
  }

  static func info(_ id: String, _ label: String, value: String = "", tone: MPTone = .tx2, help: [AboutHelpLine] = []) -> SettingsItem {
    var it = SettingsItem(id, label, .info)
    it.value = value
    it.valueTone = tone
    it.help = help
    return it
  }

  static func failed(_ on: Bool, _ text: String) -> [AboutHelpLine] { on ? [AboutHelpLine(text, .red)] : [] }

  static func options(_ o: [(id: String, label: String)]) -> [SettingsOption] {
    o.map { SettingsOption(id: $0.id, word: $0.label.lowercased()) }
  }

  /// Wiersz z `OnbRow` (stan po prawej albo przycisk jako akcja wiersza).
  static func row(_ r: OnbRow, perform: @escaping (OnbAction) -> Void) -> SettingsItem {
    var it = SettingsItem(r.id, r.title.lowercased(), .info)
    it.help = r.subtitle.isEmpty ? [] : [AboutHelpLine(r.subtitle)]
    switch r.trailing {
    case let .status(t, tone, _):
      it.value = t.lowercased()
      it.valueTone = tone == .bad ? .red : (tone == .waiting ? .amber : .tx2)
    case let .button(b):
      it.kind = .action
      it.enabled = b.enabled && r.look != .locked
      it.run = SettingsAct(buttonWord(b.label)) { perform(b.action) }
    case .none: break
    }
    if r.look == .locked { it.enabled = false }
    return it
  }

  /// Nazwy okien i stron, które etykieta przycisku zachowuje w pisowni ze stałych (reszta etykiety małą literą).
  static let properNames: [String] = {
    var n = [HubCopy.windowTitle, SetupCopy.Classic.windowTitle, HealthSummary.title]
    n += HubStepID.allCases.map(\.title)
    n += SetupPage.allCases.map(\.title)
    n += SettingsPage.allCases.map(\.title)
    return Array(Set(n)).sorted { $0.count > $1.count }
  }()

  /// Etykieta przycisku z `OnbRow` małą literą (okno pisze wielką tylko pierwszą), z nazwami własnymi okien i stron
  /// w pisowni ze stałych: „Open Get started”, nie „Open get started”.
  static func buttonWord(_ label: String) -> String {
    var out = ""
    var rest = Substring(label)
    while !rest.isEmpty {
      // Najwcześniejsze trafienie; przy równym początku dłuższa nazwa (lista jest posortowana od najdłuższej).
      var best: Range<Substring.Index>?
      var bestName = ""
      for n in properNames {
        guard let r = rest.range(of: n) else { continue }
        if best == nil || r.lowerBound < best!.lowerBound { best = r; bestName = n }
      }
      guard let r = best else { out += rest.lowercased(); break }
      out += rest[rest.startIndex..<r.lowerBound].lowercased()
      out += bestName
      rest = rest[r.upperBound...]
    }
    return out
  }

  static let setUp: (SettingsActions) -> SettingsItem = { a in
    action("setup", "set up this Mac", value: "›", help: [AboutHelpLine("Permissions, hooks and the guide in one window.")],
           SettingsAct("open") { a.command(.openSetup) })
  }

  // MARK: general

  /// Zdanie pod wierszem, gdy zapis pola nie doszedł do usługi albo usługa go nie przyjęła (inaczej niż zła wartość).
  static let notSaved = "modularOS didn't save it. Try again."

  static func general(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    var name = SettingsItem("name", "your name", .text(s.ownerName))
    name.value = s.ownerName.isEmpty ? "not set" : s.ownerName
    name.valueTone = s.ownerName.isEmpty ? .dim : .tx2
    name.help = [s.nameInvalid ? AboutHelpLine("Up to 50 characters, no control characters.", .red)
      : s.nameSaveFailed ? AboutHelpLine(notSaved, .red)
      : AboutHelpLine("Glauka uses it when she talks to you.")]
    name.placeholder = "Name"
    name.commit = { v, done in a.setOwnerName(v, done) }
    var items: [SettingsItem] = [
      widget(s, a),
      toggle("login", "open at login", s.loginItem, help: "Start modularOS when you log in.", a.setLoginItem),
      choice("language", "language", options([("en", "English"), ("pl", "Polski")]), selected: s.language,
             help: [AboutHelpLine(s.widget.appMode != .notchOnly ? "Glauka and the board speak this language."
                                    : "Glauka speaks this language.")], a.setLanguage),
      name,
      toggle("keyHints", "show keyboard hints", s.widget.keyHints,
             help: "Show which keys do what. Shortcuts work either way.", a.setKeyHints),
      setUp(a),
    ]
    // Okno klasyczne: widget stoi na stronie Notch, a „Get started” jest w menu paska.
    if s.classic { items.removeAll { ["widget", "setup"].contains($0.id) } }
    return SettingsRowsModel(items: items)
  }

  static func widget(_ s: SettingsState, _ a: SettingsActions) -> SettingsItem {
    toggle("widget", "widget in the notch", s.widget.widgetEnabled,
           help: s.classic ? "Dots next to the camera. Hover to look." : "Dots next to the camera. Hover to look, click to keep it open.",
           a.setWidget)
  }

  // MARK: Glauka

  static func glauka(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let k = s.voiceKey
    let w = s.widget
    let rv = ReplyVoice.resolved(w.replyVoice, hasKey: k.key.masked != nil, cloudVoice: k.cloudVoice)
    let on = w.glaukaCharacter
    func shortcut(_ id: String, _ label: String, _ cur: GlaukaHotkey?, _ def: GlaukaHotkey, help: String,
                  set: @escaping (GlaukaHotkey?) -> Void, reject: @escaping (GlaukaHotkey) -> String?) -> SettingsItem {
      var it = SettingsItem(id, label, .shortcut(cur, def))
      it.value = cur?.display ?? "off"
      it.valueTone = cur == nil ? .dim : .tx2
      // Okno klasyczne nie ma pola skrótu: zmianę zaczyna przycisk „Record”.
      it.help = [AboutHelpLine(s.classic ? help.replacingOccurrences(of: "Click the field to record another shortcut.",
                                                                       with: "Click Record to pick another one.") : help)]
      it.enabled = on
      it.setShortcut = set
      it.reject = reject
      it.remove = SettingsAct("off") { set(nil) }
      return it
    }
    var items: [SettingsItem] = [
      toggle("glauka", "Glauka", on, help: "Click her to choose who answers. Write and speak sit next to her.",
             a.setGlaukaCharacter),
      shortcut("look", SettingsView.lookShortcutTitle.lowercased(), w.lookHotkey, .default,
               help: SettingsView.lookHotkeySub(w.lookHotkey, types: s.lookHotkeyTypes), set: a.setLookHotkey,
               reject: { GlaukaHotkey.conflict($0, other: w.toggleHotkey, otherIsLook: false)
                 ?? GlaukaHotkey.conflictWithWrite($0, write: w.writeHotkey) }),
      shortcut("toggle", SettingsView.toggleShortcutTitle.lowercased(), w.toggleHotkey, .toggleDefault,
               help: SettingsView.toggleHotkeySub(w.toggleHotkey, types: s.toggleHotkeyTypes), set: a.setToggleHotkey,
               reject: { GlaukaHotkey.conflict($0, other: w.lookHotkey, otherIsLook: true)
                 ?? GlaukaHotkey.conflictWithWrite($0, write: w.writeHotkey) }),
      shortcut("write", SettingsView.writeShortcutTitle.lowercased(), w.writeHotkey, .writeDefault, help: GlaukaHotkey.writeSub(w.writeHotkey),
               set: a.setWriteHotkey,
               reject: { GlaukaHotkey.conflict($0, other: w.lookHotkey, otherIsLook: true)
                 ?? GlaukaHotkey.conflict($0, other: w.toggleHotkey, otherIsLook: false) }),
      toggle("images", "never send images", s.neverSendImages,
             help: "Look sends only the text read on this Mac. The picture never leaves it.", enabled: on, a.setNeverSendImages),
      toggle("drum", "turn the drum with Tab", w.drumTab,
             help: "In Glauka's field, Tab picks the next advisor and ⇧Tab the previous one.", enabled: on, a.setDrumTab),
      toggle("capture", "hide from screen sharing", w.hideGlaukaFromCapture,
             help: GlaukaShareVisibility.settingTitle + ". " + GlaukaShareVisibility.settingSub, a.setHideFromCapture),
      toggle("listen", "keep listening after a reply", w.keepListening, help: VoicePaneCopy.keepListeningSub,
             enabled: on && rv != .off, a.setKeepListening),
      toggle("comments", "comments after events", s.glauka ?? false,
             help: s.glauka == nil ? "Needs a newer modularOS background service."
               : "A few words when your watched agent finishes, fails or needs you.",
             enabled: s.glauka != nil && on, a.setGlauka),
      choice("voice", "Glauka's voice", replyVoices, selected: rv.rawValue,
             help: [AboutHelpLine(VoicePaneCopy.replyVoiceSub(rv, hasKey: k.key.masked != nil))]) { id in
        if let v = ReplyVoice(rawValue: id) { a.setReplyVoice(v) }
      },
    ]
    if s.classic {
      // Okno klasyczne: głos i nasłuch mają swój dodatek (Voice); obrót bębna Tabem działa po cichu.
      items.removeAll { ["drum", "listen", "voice"].contains($0.id) }
    } else if k.key.masked == nil {
      items.append(action("elevenlabs", "ElevenLabs key", value: "voice ›",
                          help: [AboutHelpLine("For the ElevenLabs voice, paste your key in voice.")],
                          SettingsAct("open voice") { a.select(.voice) }))
    }
    return SettingsRowsModel(lead: s.glaukaNeedsClaude ? [AboutHelpLine(NeedsClaude.glaukaSettings)] : [], items: items)
  }

  static let replyVoices = [SettingsOption(id: "cloud", word: "ElevenLabs"), SettingsOption(id: "mac", word: "this Mac"),
                            SettingsOption(id: "off", word: "off")]

  // MARK: customize

  static func customize(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    if s.classic { return notch(s, a) }
    let c = s.customize
    let live = c.available
    var items: [SettingsItem] = [
      choice("dots", "dots show", CustomizePane.dotsOptions(pluginConnected: c.pluginConnected).map {
        SettingsOption(id: $0.id, word: $0.label.lowercased(), enabled: $0.enabled)
      }, selected: c.setting.rawValue,
      help: [AboutHelpLine(CustomizePane.dotsSub(c))] + failed(c.failed == "dots", c.failedText ?? CustomizePane.saveFailed),
      enabled: live) { id in if let d = WidgetDotsSetting(rawValue: id) { a.customize.setDots(d) } },
      choice("layout", "layout", options(CustomizePane.layoutOptions), selected: c.sides.rawValue,
             help: [AboutHelpLine(CustomizePane.layoutSub)]) { id in if let x = WidgetSides(rawValue: id) { a.customize.setSides(x) } },
    ]
    for p in c.customProjects {
      items.append(action("project:\(p.id)", p.label.isEmpty ? "project" : p.label, value: CustomizePane.folders(p.folders.count),
                          help: [AboutHelpLine(CustomizePane.projectsSub)], enabled: live,
                          SettingsAct("edit") { a.customize.editProject(p) }))
    }
    items.append(action("newProject", "new project…", help: [AboutHelpLine(CustomizePane.projectsSub)]
                          + failed(c.failed == "projects", c.failedText ?? CustomizePane.saveFailed),
                        enabled: live, SettingsAct("new") { a.customize.newProject() }))
    items.append(action("following", WidgetFollowCopy.pinned.lowercased(), value: "\(c.followed)",
                        help: [AboutHelpLine(WidgetFollowCopy.count(c.followed))]
                          + failed(c.failed == "following", c.failedText ?? CustomizePane.saveFailed),
                        enabled: live,
                        c.followed > 0 ? SettingsAct(WidgetFollowCopy.unfollowAll.lowercased()) { a.customize.unfollowAll() } : nil))
    return SettingsRowsModel(lead: live ? [] : [AboutHelpLine(CustomizePane.serviceDown)], items: items)
  }

  // MARK: Notch (okno klasyczne: sekcja customize na stronie Notch)

  static let notchLead = "What you see next to the camera."
  static let soundHelp = "A short sound when a pinned agent asks or finishes."
  static let interruptHelp = "Only for turns longer than this. Quick replies stay quiet."
  static let projectsHelp = "Folders are grouped by repo."
  static let dotsHelp = "What each dot stands for."

  /// „Main, Docs. Pinned agents sit right of the camera and show their progress.” — strona z układu (`sides`: przypięci
  /// stoją po stronie śledzonych); bez przypiętych jedno zdanie, jak przypiąć.
  static func pinnedSentence(_ names: [String], sides: WidgetSides) -> String {
    names.isEmpty ? "None yet. Pin an agent from its row in the notch."
      : names.joined(separator: ", ") + ". Pinned agents sit \(sides.followOnLeft ? "left" : "right") of the camera and show their progress."
  }

  /// Strona Notch: (usługa z „Restart”, gdy nie działa), widget, kropki, przypięci agenci z „Unpin all”, dźwięk, próg
  /// przerwania, projekty. Stan progu, dźwięku i przypiętych pochodzi z reguł powiadomień (`s.notifications`); bez usługi
  /// wiersze są wygaszone.
  static func notch(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let c = s.customize
    let n = s.notifications
    let r = n.shown
    let live = c.available
    var items: [SettingsItem] = []
    // Usługa agentów nie działa: wiersz z „Restart” na górze strony (jak na Notifications).
    if !live || !n.reachable, let restart = a.notifications.restartService {
      items.append(action("service", "agents service", value: "not running", help: [AboutHelpLine(NotificationsPane.serviceDown)],
                          SettingsAct(NotificationsPane.restart.lowercased(), restart)))
    }
    items.append(widget(s, a))
    items.append(choice("dots", "dots show", CustomizePane.dotsOptions(pluginConnected: c.pluginConnected).map {
      SettingsOption(id: $0.id, word: $0.label.lowercased(), enabled: $0.enabled)
    }, selected: c.setting.rawValue,
    help: [AboutHelpLine(c.effective == nil && c.setting != .obsidianTabs ? dotsHelp : dotsHelp + " " + CustomizePane.dotsSub(c))]
      + failed(c.failed == "dots", c.failedText ?? CustomizePane.saveFailed),
    enabled: live) { id in if let d = WidgetDotsSetting(rawValue: id) { a.customize.setDots(d) } })
    let names = n.follow ? n.followNames : n.focusNames
    // Imiona stoją w zdaniu pod nazwą, więc bez liczby obok przycisku.
    items.append(action("following", WidgetFollowCopy.pinned.lowercased(),
                        help: [AboutHelpLine(pinnedSentence(names, sides: c.sides))] + failed(n.failed == "focus", NotificationsPane.saveFailed),
                        enabled: n.reachable,
                        names.isEmpty ? nil : SettingsAct(WidgetFollowCopy.unfollowAll.lowercased(), a.notifications.clearFocus)))
    items.append(toggle("sounds", "sound when an agent needs you", s.widget.soundsOn, help: soundHelp, a.notifications.setSounds))
    let custom = NotificationRules.minTurnOptions.contains(r.minTurnMs) ? [] : [AboutHelpLine(NotificationsPane.interruptCustom(ms: r.minTurnMs))]
    items.append(choice("minTurn", "interrupt after", options(NotificationsPane.minTurnOptions),
                        selected: NotificationsPane.selected(r.minTurnMs, in: NotificationRules.minTurnOptions),
                        help: [AboutHelpLine(interruptHelp)] + custom + failed(n.failed == "minTurn", NotificationsPane.saveFailed),
                        enabled: n.reachable) { id in if let v = Int(id) { a.notifications.setMinTurn(v) } })
    // Banery i podsumowanie po powrocie (dawna strona Notifications): te same zapisy reguł, opis jednym zdaniem.
    var banners = toggle("banners", "banners", r.banners, help: NotificationsPane.bannersNotch, enabled: n.reachable,
                         a.notifications.setBanners)
    banners.help += failed(n.failed == "banners", NotificationsPane.saveFailed)
    items.append(banners)
    items.append(choice("away", "welcome-back summary", options(NotificationsPane.awayOptions),
                        selected: NotificationsPane.selected(r.awayAfterMs, in: NotificationRules.awayOptions),
                        help: [AboutHelpLine(NotificationsPane.awayNotch)] + failed(n.failed == "away", NotificationsPane.saveFailed),
                        enabled: n.reachable) { id in if let v = Int(id) { a.notifications.setAway(v) } })
    // Projekty: wiersz „Projects” z „New project…”, pod nim każdy projekt własny z „Edit”.
    items.append(action("newProject", "projects",
                        help: [AboutHelpLine(projectsHelp)] + failed(c.failed == "projects", c.failedText ?? CustomizePane.saveFailed),
                        enabled: live, SettingsAct("new project…") { a.customize.newProject() }))
    for p in c.customProjects {
      items.append(action("project:\(p.id)", p.label.isEmpty ? "project" : p.label,
                          help: [AboutHelpLine(CustomizePane.folders(p.folders.count))], enabled: live,
                          SettingsAct("edit") { a.customize.editProject(p) }))
    }
    var lead = [AboutHelpLine(notchLead)]
    if !live { lead.append(AboutHelpLine(CustomizePane.serviceDown)) }
    if !n.reachable { lead.append(AboutHelpLine(NotificationsPane.serviceDown)) }
    return SettingsRowsModel(lead: lead, items: items)
  }

  /// Strona Notifications w oknie klasycznym: reguła przerywania jako zdania nad wierszami, banery, podsumowanie po
  /// powrocie, usługa (gdy nie działa). Dźwięk, próg i przypięci stoją na stronie Notch.
  static func notificationRules(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let n = s.notifications
    let r = n.shown
    let live = n.reachable
    var items: [SettingsItem] = []
    if !live, let restart = a.notifications.restartService {
      items.append(action("service", "agents service", value: "not running", help: [AboutHelpLine(NotificationsPane.serviceDown)],
                          SettingsAct(NotificationsPane.restart.lowercased(), restart)))
    }
    var banners = toggle("banners", "banners", r.banners, help: NotificationsPane.bannersSub, enabled: live, a.notifications.setBanners)
    banners.help += failed(n.failed == "banners", NotificationsPane.saveFailed)
    items.append(banners)
    items.append(choice("away", "welcome-back summary", options(NotificationsPane.awayOptions),
                        selected: NotificationsPane.selected(r.awayAfterMs, in: NotificationRules.awayOptions),
                        help: [AboutHelpLine(NotificationsPane.awaySub)] + failed(n.failed == "away", NotificationsPane.saveFailed),
                        enabled: live) { id in if let v = Int(id) { a.notifications.setAway(v) } })
    let lead = [AboutHelpLine(NotificationsPane.ruleIntro), AboutHelpLine("1  " + NotificationsPane.ruleOne(follow: n.follow)),
                AboutHelpLine("2  " + NotificationsPane.ruleTwo(minTurnMs: r.minTurnMs)), AboutHelpLine(NotificationsPane.ruleOutro)]
    return SettingsRowsModel(lead: lead + (live ? [] : [AboutHelpLine(NotificationsPane.serviceDown)]), items: items)
  }

  // MARK: notifications

  static func notifications(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    if s.classic { return notificationRules(s, a) }
    let n = s.notifications
    let r = n.shown
    let live = n.reachable
    var items: [SettingsItem] = []
    if !live, let restart = a.notifications.restartService {
      items.append(action("service", "agents service", value: "not running", help: [AboutHelpLine(NotificationsPane.serviceDown)],
                          SettingsAct(NotificationsPane.restart.lowercased(), restart)))
    }
    let custom = NotificationRules.minTurnOptions.contains(r.minTurnMs) ? [] : [AboutHelpLine(NotificationsPane.interruptCustom(ms: r.minTurnMs))]
    items.append(choice("minTurn", "interrupt after", options(NotificationsPane.minTurnOptions),
                        selected: NotificationsPane.selected(r.minTurnMs, in: NotificationRules.minTurnOptions),
                        help: [AboutHelpLine(NotificationsPane.ruleIntro), AboutHelpLine("1  " + NotificationsPane.ruleOne(follow: n.follow)),
                               AboutHelpLine("2  " + NotificationsPane.ruleTwo(minTurnMs: r.minTurnMs)),
                               AboutHelpLine(NotificationsPane.ruleOutro, .dim)] + custom
                          + failed(n.failed == "minTurn", NotificationsPane.saveFailed),
                        enabled: live) { id in if let v = Int(id) { a.notifications.setMinTurn(v) } })
    items.append(toggle("sounds", "sounds", s.widget.soundsOn, help: NotificationsPane.soundsSub, a.notifications.setSounds))
    var banners = toggle("banners", "banners", r.banners, help: NotificationsPane.bannersSub, enabled: live, a.notifications.setBanners)
    banners.help += failed(n.failed == "banners", NotificationsPane.saveFailed)
    items.append(banners)
    items.append(choice("away", "welcome-back summary", options(NotificationsPane.awayOptions),
                        selected: NotificationsPane.selected(r.awayAfterMs, in: NotificationRules.awayOptions),
                        help: [AboutHelpLine(NotificationsPane.awaySub)] + failed(n.failed == "away", NotificationsPane.saveFailed),
                        enabled: live) { id in if let v = Int(id) { a.notifications.setAway(v) } })
    let names = n.follow ? n.followNames : n.focusNames
    items.append(action("following", WidgetFollowCopy.pinned.lowercased(), value: "\(names.count)",
                        help: [AboutHelpLine(n.follow ? NotificationsPane.following(names: n.followNames)
                                               : NotificationsPane.following(bells: n.bells, focusNames: n.focusNames))]
                          + failed(n.failed == "focus", NotificationsPane.saveFailed),
                        enabled: live, names.isEmpty ? nil : SettingsAct(WidgetFollowCopy.unfollowAll.lowercased(), a.notifications.clearFocus)))
    if !s.classic, let guide = a.notifications.showGuide {
      items.append(action("guide", "guide", value: "›", help: [AboutHelpLine("How agents interrupt you, step by step.")],
                          SettingsAct("show", guide)))
    }
    return SettingsRowsModel(lead: live ? [] : [AboutHelpLine(NotificationsPane.serviceDown)], items: items)
  }

  // MARK: voice

  /// `systemHasSpeechModels`: system ma model mowy w ogóle (macOS 26); test podaje go wprost.
  static func voice(_ s: SettingsState, _ a: SettingsActions,
                    systemHasSpeechModels: Bool = VoiceAssets.supported) -> SettingsRowsModel {
    let k = s.voiceKey
    let w = s.widget
    let rv = ReplyVoice.resolved(w.replyVoice, hasKey: k.key.present, cloudVoice: k.cloudVoice)
    var items: [SettingsItem] = [
      toggle("readAloud", "read replies aloud", w.readAloud, help: VoicePaneCopy.readAloudSub, a.setReadAloud),
      toggle("remarks", "read the superagent's remarks aloud", w.readRemarks, help: VoicePaneCopy.remarksSub, enabled: w.readAloud,
             a.setReadRemarks),
      choice("voice", "Superagent's voice", replyVoices, selected: rv.rawValue,
             help: [AboutHelpLine(VoicePaneCopy.replyVoiceSub(rv, hasKey: k.key.masked != nil))]) { id in
        if let v = ReplyVoice(rawValue: id) { a.setReplyVoice(v) }
      },
    ]
    if rv == .cloud {
      var key = SettingsItem("key", "ElevenLabs key", .secret)
      switch k.key {
      case let .stored(masked, _): key.value = masked
      case .unreadable: key.value = "unreadable"; key.valueTone = .amber
      case .none: key.value = "not set"; key.valueTone = .dim
      }
      key.help = [AboutHelpLine(VoicePaneCopy.keySub(k), k.invalid != nil || k.key == .unreadable ? .amber : .tx2)]
      key.placeholder = VoicePaneCopy.keyPlaceholder
      if k.key == .none { key.commit = { v, done in a.voiceKey.save(v); done(.shownByRow) } } else { key.remove = SettingsAct("remove", a.voiceKey.remove) }
      items.append(key)
      if k.key.masked != nil {
        items.append(toggle("keySuperagent", "let superagent use this key", k.key.superagent, help: VoicePaneCopy.superagentSub,
                            a.voiceKey.setSuperagent))
      }
    }
    items.append(toggle("listen", "keep listening after a reply", w.keepListening, help: VoicePaneCopy.keepListeningSub,
                        enabled: rv != .off, a.setKeepListening))
    if let j = s.journal {
      items.append(toggle("journal", "keep a work journal", j, help: VoicePaneCopy.journalSub, a.setJournal))
    }
    if let v = s.voiceText { items.append(info("mac", "voice on this Mac", help: [AboutHelpLine(v)])) }
    if let m = s.speechModel {
      // Pobranie tylko przy modelu do pobrania (także po nieudanej próbie); w toku, gotowy i bez modelu — sam stan.
      let shown = speechModelShown(m, systemHasSpeechModels: systemHasSpeechModels)
      let help = [AboutHelpLine(AgentCopy.speechModelHelp)] + (shown.note.map { [AboutHelpLine($0, .dim)] } ?? [])
      if m.canDownload {
        var row = action("speechModel", AgentCopy.speechModelRow, value: shown.value, help: help,
                         SettingsAct(speechModelDownload, a.downloadSpeechModel))
        row.valueTone = shown.tone
        items.append(row)
      } else {
        items.append(info("speechModel", AgentCopy.speechModelRow, value: shown.value, tone: shown.tone, help: help))
      }
    }
    items.append(action("test", "test voice", help: VoicePaneCopy.testLine(k.test).map { [AboutHelpLine($0)] } ?? [],
                        SettingsAct("test", a.voiceKey.test)))
    return SettingsRowsModel(lead: [AboutHelpLine(VoicePaneCopy.sectionLead)], items: items)
  }

  /// Słowa stanu wiersza „speech model” i przycisk pobrania.
  static let speechModelDownloaded = "downloaded"
  static let speechModelMissing = "not on this Mac"
  static let speechModelUnavailable = "not available"
  static let speechModelFailed = "didn't work"
  static let speechModelChecking = "checking…"
  static let speechModelDownload = "download"
  static let speechModelNoModel = "This Mac has no speech model for this language. You can type instead."
  static let speechModelOldSystem = "Needs macOS 26 or later."

  /// Wartość wiersza „speech model”: gotowy, do pobrania, procent pobierania, nieudana próba (i „sprawdzam”).
  /// Brak modelu ma dwie przyczyny: za stary system albo brak modelu dla języka; każda ma własne zdanie.
  static func speechModelShown(_ m: SpeechModelState,
                               systemHasSpeechModels: Bool = VoiceAssets.supported) -> (value: String, tone: MPTone, note: String?) {
    if let p = m.download.percent { return ("\(p)%", .tx2, nil) }
    switch m.asset {
    case .installed: return (speechModelDownloaded, .tx2, nil)
    case .supported: return m.download == .failed ? (speechModelFailed, .amber, nil) : (speechModelMissing, .dim, nil)
    case .unsupported: return (speechModelUnavailable, .dim, systemHasSpeechModels ? speechModelNoModel : speechModelOldSystem)
    case .unknown: return (speechModelChecking, .dim, nil)
    }
  }

  // MARK: superagent

  static let superagentLead = "Glauka can drive an agent toward a goal you give her. She never pushes, deploys, deletes, pays or answers permissions on her own."
  static let superagentLimits = "Limits stay on in every mode: 5 prompts per goal, 3 agents on auto, and a stop for anything on the never-alone list."

  static func superagent(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let p = s.superagent
    var m = SettingsRowsModel(lead: [AboutHelpLine(superagentLead)])
    guard p.available else {
      m.items = [info("service", "superagent", value: "unavailable", tone: .dim, help: [AboutHelpLine(SuperagentCommands.oldDaemon)])]
      return m
    }
    guard let st = p.settings else {
      m.items = [info("reading", "superagent", value: "reading…", tone: .dim)]
      return m
    }
    // „autopilot” wysyła od razu: podniesienie zaufania przy wysyłce, więc tylko `⌘↵` albo klik w słowo.
    var mode = choice("mode", "mode", SuperagentMode.allCases.map {
      SettingsOption(id: $0.rawValue, word: $0 == .countdown ? "countdown (default)" : $0.title.lowercased(),
                     needsTrust: $0 == .autopilot)
    }, selected: st.mode.rawValue, help: [AboutHelpLine(st.mode.sentence)], enabled: !p.saving) { id in
      if let mode = SuperagentMode(rawValue: id) { a.superagent.setMode(mode) }
    }
    if st.mode != .autopilot { mode.trust = SettingsAct("autopilot") { a.superagent.setMode(.autopilot) } }
    // Okno klasyczne: w tym wydaniu superagent niczego nie wysyła bez kliknięcia, więc wybór trybu jest ukryty.
    if !s.classic { m.items.append(mode) }
    m.items.append(toggle("chronicle", "chronicle", st.kronikaEnabled,
                          help: st.kronikaEnabled
                            ? "Glauka keeps your prompts, turn summaries and results as text files on this Mac. Secrets are masked."
                            : "Off. Glauka doesn't keep a record of your work.",
                          enabled: !p.saving, a.superagent.setKronika))
    if st.kronikaEnabled {
      let path = st.effectiveDir ?? st.dir ?? st.defaultDir ?? "Default"
      let home = NSHomeDirectory()
      let short = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
      var folder = action("folder", "folder", value: String(short), help: [AboutHelpLine(String(short)), AboutHelpLine(st.gitSentence)],
                          enabled: !p.saving, SettingsAct("choose…", a.superagent.chooseDir))
      if st.dir != nil { folder.remove = SettingsAct("default", a.superagent.defaultDir) }
      m.items.append(folder)
    }
    if let n = p.note { m.notes.append(AboutHelpLine(n, .red)) }
    m.notes.append(AboutHelpLine(superagentLimits, .dim))
    return m
  }

  // MARK: Claude Code

  static func claude(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let hooks = row(s.hooks) { if case let .settings(c) = $0 { a.command(c) } }
    let agents = agentRows(s.agents, a)
    // Okno klasyczne (strona Agents): dawne prompty i notatki z nauki z „Open”. Przełącznik automatycznej zgody na
    // czytanie plików (`AutoApproveReadsRow`) nie ma tu wiersza: usługa jeszcze go nie przyjmuje, kod zostaje.
    let rest = s.classic ? [AgentsLearnPane.prompts(s.learn), AgentsLearnPane.learned(s.learn)].map { r in
      action(r.id, r.title, help: [AboutHelpLine(r.help)], SettingsAct("open") { a.openLearn(r.target) })
    } : [setUp(a)]
    let file = superagentFileRow(SuperagentFile.status(file: SuperagentFile.path(home: NSHomeDirectory())))
    return SettingsRowsModel(lead: [AboutHelpLine(ClaudePane.lead)], items: [hooks] + agents + [file] + rest)
  }

  /// „What your superagent knows”: stan pliku bez treści, zdanie o wysyłce i ścieżka; „open” otwiera plik w domyślnym
  /// edytorze (szablon, gdy go nie ma), „copy” kopiuje pełną ścieżkę. `open` i `copyPath` podmieniane w testach.
  static func superagentFileRow(_ st: SuperagentFile.Status, now: Date = Date(), home: String = NSHomeDirectory(),
                                open: @escaping () -> Void = { SuperagentFileOpener.open() },
                                copyPath: @escaping (String) -> Void = SettingsRows.copyToPasteboard) -> SettingsItem {
    let help = SuperagentFilePane.help(st, now: now).enumerated().map { i, t in AboutHelpLine(t, i == 0 && st.state == .skipped ? .amber : .tx2) }
    // Stan stoi w pierwszym zdaniu pomocy, nie po prawej: obok dwóch przycisków kolumna zdań byłaby za wąska.
    var it = action("superagentFile", SuperagentFilePane.title, help: help, SettingsAct("open", open))
    let path = SuperagentFile.path(home: home)
    it.copy = SettingsAct("copy path") { copyPath(path) }
    return it
  }

  static func copyToPasteboard(_ text: String) {
    guard !TestRun.isActive else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// Sterowanie przez agenta: przełącznik, wpisywanie do okien Terminal.app (ta sama operacja co
  /// `agents.terminal-app`; wygaszony, dopóki usługa nie podała stanu), „Set up…” bez znacznika gestu i lista ostatnich
  /// zmian (bez wartości `personal` i `secret`: zdanie ze śladu, jak szara linia przy wcięciu).
  static func agentRows(_ p: AgentsPaneState, _ a: SettingsActions) -> [SettingsItem] {
    var items = [toggle("agentsSwitch", AgentCopy.switchRow, p.mayChange, help: AgentCopy.switchHelp, a.setAgentsMayChange)]
    var terminal = toggle("agentsTerminalApp", AgentCopy.terminalAppRow, p.terminalApp ?? false, help: AgentCopy.terminalAppHelp,
                          enabled: p.terminalApp != nil, a.setTerminalAppSend)
    terminal.help += failed(p.terminalAppFailed, AgentCopy.terminalAppFailed)
    items.append(terminal)
    if !p.installedByGesture {
      items.append(action("agentsSetUp", AgentCopy.setUpRow, help: [AboutHelpLine(AgentCopy.setUpHelp)],
                          SettingsAct("open", a.setUpAgents)))
    }
    let recent = p.changes.suffix(AgentsPaneState.shown).reversed().flatMap { e -> [AboutHelpLine] in
      var lines = [AboutHelpLine(changeLine(e), .tx2)]
      // Zgłoszenie agenta: pod linią tekst po masce, dokładnie ten, który wyszedł.
      if e.key == AgentOpKey.aboutReport.rawValue, let text = reportText(e.value) {
        lines.append(AboutHelpLine(AgentCopy.reportSentText + " " + text, .dim))
      }
      return lines
    }
    items.append(info("agentsChanges", AgentCopy.changesRow,
                      help: recent.isEmpty ? [AboutHelpLine(AgentCopy.changesNone)] : Array(recent)))
    return items
  }

  static let changeTime: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
  }()

  /// „14:05  Claude changed “sound when an agent needs you” to on.”; bez zmiany: „14:05  “remote access”: not allowed
  /// (Claude)”.
  static func changeLine(_ e: AgentChangeEntry) -> String {
    let caller = AgentCaller(rawValue: e.agent) ?? .terminal
    let spec = AgentOpKey(rawValue: e.key).map(AgentOperations.spec)
    let label = spec?.label ?? e.key
    let plain = spec.map { $0.kind == .set && $0.value == .plain && $0.type != .text } ?? false
    let time = changeTime.string(from: e.at)
    if e.key == AgentOpKey.aboutReport.rawValue {
      return time + "  " + AgentCopy.reportTrail(caller, code: ReportCode.valid(e.value) ? e.value : nil)
    }
    if e.result == AppOpsResult.applied.rawValue {
      return time + "  " + AgentCopy.trail(caller, label: label, value: plain && !e.value.isEmpty ? e.value : nil)
    }
    let who: String
    switch caller {
    case .claude: who = "Claude"
    case .codex: who = "Codex"
    case .terminal: who = "a command"
    }
    let result = e.result == AppOpsResult.failed.rawValue ? AgentCopy.causeText(e.knownCause) : changeResult[e.result] ?? e.result
    return "\(time)  “\(label)”: \(result) (\(who))"
  }

  /// Tekst po masce zgłoszenia agenta o tym numerze (plik usługi w katalogu telemetrii). Testy podmieniają.
  static var reportText: (String) -> String? = { code in
    TestRun.isActive ? nil : TelemetryAgentReports.text(code: code, files: TelemetryFiles(paths: AppConfig.paths))
  }

  /// Wynik wpisu, który niczego nie zmienił (`failed` mówi przyczynę: `AgentCopy.causeText`).
  static let changeResult = ["declined": "not allowed", "timeout": "no answer", "busy": "busy", "no-notch": "widget off"]

  // MARK: remote access

  static let addressRule = "Use the https:// address from your private network."
  static let tailnetOffEffect = "Turning it off lets any network that reaches this Mac's address open the sign-in page."
  static let unlockEffect = "Unlocking lets anyone who reaches the sign-in page try passwords again."
  static let tailnetOffHint = "To turn it off, click Turn off."
  static let commandSentence = "Copy this command and run it once in Terminal, so your phone can reach this Mac over your private network."
  static let closeSentence = "To close it again later, click Copy command to close and run that in Terminal."

  static func remote(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    var items: [SettingsItem] = []
    let r = a.remote
    for row in RemotePane.rows(s.remote) {
      let help = row.row.subtitle.isEmpty ? [] : [AboutHelpLine(row.row.subtitle)]
      switch row.id {
      case "remote" where row.toggle != nil:
        // Włączenie otwiera drugie drzwi do tego Maca: najpierw arkusz z całym zdaniem i „Turn On”.
        items.append(toggle("remote", "remote access", row.toggle ?? false, help: row.row.subtitle, enabled: row.toggleEnabled) { v in
          if v { a.nav(.sheet(.remoteEnable)) } else { r.setEnabled(false) }
        })
      case "push":
        items.append(toggle("push", "phone notifications", row.toggle ?? false, help: row.row.subtitle, r.setPush))
      case "tailnet":
        // Wyłączenie ochrony obniża zaufanie: tylko `⌘↵` albo przycisk „Turn off”, ze skutkiem w pomocy wiersza.
        // Przełącznik w oknie klasycznym pokazuje stan; klik w włączony nic nie wyłącza, tylko wskazuje przycisk.
        var it = toggle("tailnet", "private network only", row.toggle ?? false, help: row.row.subtitle, r.setTailnetOnly)
        if row.toggle == true {
          it.offByTrust = true
          it.help.append(AboutHelpLine(tailnetOffEffect))
          it.trust = SettingsAct("turn off") { r.setTailnetOnly(false) }
          it.set = { v in if v { r.setTailnetOnly(true) } else { a.nav(.note(tailnetOffHint)) } }
        }
        items.append(it)
      case "password":
        let label = row.buttons.first?.label.lowercased() ?? "set…"
        items.append(action("password", "password", value: label == "change…" ? "set" : "not set", help: help,
                            SettingsAct(label) { a.nav(.sheet(.remotePassword)) }))
      case "address":
        var it = SettingsItem("address", "address", .text(row.field ?? ""))
        it.value = row.field ?? "not set"
        it.valueTone = row.field == nil ? .dim : .tx2
        it.help = help
        it.placeholder = RemotePane.addressPlaceholder
        // Zapis lokalny: wynik od razu, bez „Saving…”.
        it.commit = { t, done in
          let v = t.trimmingCharacters(in: .whitespaces)
          let saved = r.setOrigin(v.isEmpty ? nil : v)
          a.nav(.note(saved ? nil : addressRule))
          done(saved ? .saved(v) : .invalid)
        }
        if let o = row.field { it.copy = SettingsAct("copy") { r.copy(o) } }
        items.append(it)
        items.append(action("detect", "detect address", help: [AboutHelpLine("Asks Tailscale for this Mac's address.")],
                            SettingsAct("detect") {
                              a.nav(.note("Looking for Tailscale…"))
                              r.detect { found in
                                guard let found else { a.nav(.note("Tailscale didn't answer. Type the address instead.")); return }
                                a.nav(.note(r.setOrigin(found) ? nil : addressRule))
                              }
                            }))
      case "command":
        // Samo polecenie nie stoi w wierszu: zdanie, po co jest, i przycisk, który je kopiuje.
        let code = row.code ?? ""
        let missing = s.remote.tailscale == .none ? [AboutHelpLine(RemotePane.notInstalled)] : []
        let close = RemotePane.closeCommand(s.remote.tailscale)
        var it = action("command", "command", help: [AboutHelpLine(commandSentence), AboutHelpLine(closeSentence)] + missing, nil)
        it.copy = SettingsAct("copy command") { r.copy(code) }
        // Polecenie zamykające wejście (`tailscale serve … off`) też bez surowej wartości: cichy przycisk kopiujący.
        it.detail = SettingsAct("copy command to close") { r.copy(close) }
        items.append(it)
      case "lock":
        // Zdjęcie blokady obniża zaufanie: bez akcji pod gołym Enterem, tylko `⌘↵` albo klik w słowo.
        var it = action("lock", "sign-in locked", help: help + [AboutHelpLine(unlockEffect)], nil)
        it.trust = SettingsAct("unlock", r.unlock)
        items.append(it)
      default:
        if row.id.hasPrefix("pending:"), let t = row.target {
          // Etykieta = sama nazwa urządzenia (wiersz się nie ucina w środku słów); słowa do porównania w całości
          // w pomocy wiersza, przed zdaniem o telefonie. Bez nich `⌘↵` nic nie robi (`trustReady`).
          let p = s.remote.pending.first { "pending:\($0.id)" == row.id }
          let words = p?.words ?? ""
          let check = help.map { AboutHelpLine($0.text.replacingOccurrences(of: "the same words", with: "the same code"), $0.tone) }
          var it = action(row.id, p?.device.name ?? row.row.title, value: "waiting",
                          help: [AboutHelpLine("Code to compare  \(words)", .tx)] + check, nil)
          it.valueTone = .amber
          it.trustWords = words
          it.trust = SettingsAct("allow") { r.allow(t) }
          it.remove = SettingsAct("deny") { r.deny(t) }
          items.append(it)
        } else if row.id.hasPrefix("device:"), let t = row.target {
          var it = action(row.id, row.row.title, help: help + [AboutHelpLine(RemotePane.revokeNote)], nil)
          it.remove = SettingsAct("revoke") { r.revoke(t) }
          items.append(it)
        } else {
          items.append(self.row(row.row) { _ in })
        }
      }
    }
    if RemotePane.showsReset(s.remote) {
      items.append(action("reset", "reset remote access…", help: [AboutHelpLine(RemotePane.resetConfirm)],
                          SettingsAct("reset…") { a.nav(.sheet(.remoteReset)) }))
    }
    return SettingsRowsModel(lead: [AboutHelpLine(RemotePane.lead)], items: items)
  }

  // MARK: mode & device

  static func module(_ s: SettingsState, _ a: SettingsActions) -> SettingsRowsModel {
    let perform: (OnbAction) -> Void = { if case let .settings(c) = $0 { a.command(c) } }
    var items: [SettingsItem] = [
      choice("mode", "mode", AppMode.allCases.map { SettingsOption(id: $0.rawValue, word: $0.short == "moduleONE" ? $0.short : $0.short.lowercased()) },
             selected: s.widget.appMode.rawValue, help: [AboutHelpLine(s.widget.appMode.subtitle)]) { id in
        if let m = AppMode(rawValue: id) { a.setMode(m) }
      },
    ]
    if s.restartNeeded {
      items.append(action("restart", "restart to apply", help: [AboutHelpLine("The new mode starts after a restart.")],
                          SettingsAct("restart") { a.command(.restartForMode) }))
    }
    if s.deviceRunning && s.widget.appMode.runsDevice {
      items += ModulePane.rows(s.module).map { row($0, perform: perform) }
    }
    if s.deviceRunning && s.canDisconnectModule && ModulePane.showsDisconnect(s.module) {
      items.append(action("disconnect", "disconnect moduleONE", SettingsAct("disconnect") { a.command(.disconnectModule) }))
    }
    return SettingsRowsModel(lead: [AboutHelpLine(ModulePane.lead)], items: items, notes: [AboutHelpLine(ModulePane.note, .dim)])
  }
}

/// Plik „What your superagent knows” u człowieka (wyłącznie klik „open” w wierszu Settings › Agents): szablon, gdy pliku nie ma
/// (nigdy nadpisanie), potem domyślny edytor; gdy edytor nie otworzy albo plik jest pominięty (dowiązanie, za duży,
/// nie tekst), tylko pokazanie w Finderze. Aplikacja nie czyta tu treści poza rozpoznaniem stanu.
enum SuperagentFileOpener {
  enum Outcome: Equatable { case opened, revealed, failed }

  /// `openFile` i `reveal`: w aplikacji NSWorkspace, w testach atrapy. W przebiegu testów bez atrap nic się nie otwiera.
  @discardableResult
  static func open(home: String = NSHomeDirectory(), fm: FileManager = .default,
                   openFile: ((URL) -> Bool)? = nil, reveal: ((URL) -> Void)? = nil) -> Outcome {
    let live = openFile == nil && reveal == nil
    if live && TestRun.isActive { return .failed }
    let opener = openFile ?? { NSWorkspace.shared.open($0) }
    let show = reveal ?? { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    let folder = AgentGuideSkill.folder(home: home)
    let file = SuperagentFile.path(folder: folder)
    var st = SuperagentFile.status(file: file, fm: fm)
    if st.state == .missing {
      guard (try? SuperagentFile.ensure(folder: folder, fm: fm)) != nil else { return .failed }
      st = SuperagentFile.status(file: file, fm: fm)
    }
    let url = URL(fileURLWithPath: file)
    if st.state == .skipped {
      // Dowiązanie pokazujemy jako wpis w folderze, nie jego cel.
      show(url)
      return .revealed
    }
    if opener(url) { return .opened }
    show(url)
    return .revealed
  }
}
