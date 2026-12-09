// Przewodnik pierwszego uruchomienia jako jedna kolumna (B8, wersja A): ekran `OnboardingScreen` (MOCore) ułożony
// w wiersze 22 pt z wartością po prawej, pomocą wiersza z fokusem i jedną linią klawiszy. Czyste dane, więc widok
// (`OnboardingView`), klawiatura okna (`GuideKeys.route` przez `SettingsPanelWindow.install(route:)`) i uprzęże widzą
// te same wiersze i te same klawisze. Fokus trzyma id wiersza; gdy wiersza z tym id już nie ma, fokus stoi na wierszu
// startowym ekranu i jest „nieświeży”: zmiana na Macu czeka na następny ruch fokusu.
// Gesty: ↑↓ po wierszach, Enter robi rzeczy bez skutków na Macu (dalej, wstecz, Ustawienia systemowe, zmiany w pliku),
// `⌘↵` wykonuje zmianę na Macu (prośba o zgodę systemową, test mikrofonu, pobranie modelu mowy, test głosu, zapis
// i cofnięcie hooków) zawsze po pokazaniu, co się stanie (pomoc wiersza z fokusem, stała stopka ze ścieżkami); spacja
// przełącza; `⌘⌫` usuwa klucz; `⌘C` kopiuje; `esc` wraca o krok (na pierwszym ekranie zamyka okno). Powtórzenie
// przytrzymanego klawisza niczego nie uruchamia. Teksty po angielsku, nazwy małą literą (nazwy własne wielką).
import AppKit
import MOCore

/// Co robi pozycja kolumny (wykonawca: `GuideWindowHost`).
enum GuideDo: Equatable {
  /// Akcja ekranu dla kontrolera (`OnboardingController.perform`).
  case onb(OnbAction)
  /// Start testu mikrofonu (po pokazaniu, czego słucha).
  case startMic
  /// Ekran zmian w pliku ustawień (z podglądu hooków).
  case diff
  /// Wiersz w edycji (pole klucza); nil kończy edycję.
  case edit(String?)
  /// „Build your vault…”: koniec przewodnika i strona „Your vault” okna Set Up.
  case buildVault
  /// Zamknięcie okna bez kończenia (przewodnik z menu, pierwszy ekran).
  case close
}

enum GuideKeyKind: String, Equatable {
  case enter = "↵", cmdEnter = "⌘↵", space = "space", cmdDelete = "⌘⌫", cmdC = "⌘C"
  /// Pozycja tylko do kliknięcia (słowo w linii klawiszy albo drugi klik w wiersz z fokusem).
  case click = ""
}

struct GuideKey: Equatable {
  var kind: GuideKeyKind
  var word: String
  var act: GuideDo
  var enabled = true
}

struct GuideLine: Equatable {
  var id: String
  var label: String
  var value = ""
  var tone: MPTone = .tx2
  var enabled = true
  /// Pomoc wiersza z fokusem: pełne zdania (nazwa zgody i to, co zrobi macOS; polecenia i ścieżki w całości).
  var help: [AboutHelpLine] = []
  var keys: [GuideKey] = []
  /// Wiersz z polem klucza (hasłowym) w edycji.
  var secretField = false
}

/// Co stoi nad wierszami pod zdaniem ekranu.
enum GuideTop: Equatable {
  case none
  /// Scena z prawdziwym widgetem (`GuideStage`) i linia „Try it”.
  case stage(tryIt: String?)
  /// Fala testu mikrofonu.
  case meter(silent: Bool)
}

struct GuideColumnModel: Equatable {
  var header: WindowHeader
  /// Zdania nad wierszami (pierwsze: tytuł ekranu).
  var lead: [AboutHelpLine] = []
  var top: GuideTop = .none
  /// Zdania pod sceną (legenda, zdanie sceny).
  var under: [AboutHelpLine] = []
  var legend = false
  var lines: [GuideLine] = []
  /// Zdania pod pomocą wiersza.
  var notes: [AboutHelpLine] = []
  /// Zdania stale pod kolumną, poza przewijaniem, nad linią klawiszy (co zmieni zapis hooków: ścieżki w całości).
  var footer: [AboutHelpLine] = []
  /// Główna zmiana na Macu ekranu (`⌘↵` przy każdym fokusie); nil = tylko klawisze wiersza.
  var main: GuideKey?
  /// Klawisze ekranu bez skutków na Macu (przewodnik: `↵ next`, `⌘⌫ skip tour`): stoją, gdy wiersz z fokusem nie ma
  /// własnego klawisza tego rodzaju.
  var keys: [GuideKey] = []
  var initialFocus: String?
  var escape: GuideDo
  /// Ekran zmian: pierwszy widoczny wiersz i liczba wierszy.
  var diffLines: [String]?

  /// Wiersz z fokusem: po id; bez id — wiersz startowy; gdy wiersza z tym id już nie ma — startowy i `stale`.
  func focus(_ id: String?) -> (index: Int?, stale: Bool) {
    guard !lines.isEmpty else { return (nil, false) }
    if let id {
      if let i = lines.firstIndex(where: { $0.id == id }) { return (i, false) }
    }
    let start = initialFocus.flatMap { s in lines.firstIndex { $0.id == s } } ?? 0
    return (start, id != nil)
  }

  /// Klawisze w linii: wiersza z fokusem, potem główna zmiana ekranu (wygrywa przy tym samym klawiszu); `⌘↵` i `⌘⌫`
  /// wiersza znikają przy fokusie nieświeżym.
  func activeKeys(_ id: String?) -> [GuideKey] {
    let (i, stale) = focus(id)
    var out: [GuideKey] = []
    if let i, lines[i].enabled {
      out = lines[i].keys.filter { k in !(main != nil && k.kind == main?.kind) }
      if stale { out.removeAll { $0.kind == .cmdEnter || $0.kind == .cmdDelete } }
    }
    out += keys.filter { k in !out.contains { $0.kind == k.kind && k.kind != .click } && k.kind != main?.kind }
    if let m = main { out.append(m) }
    return out.filter(\.enabled)
  }
}

// MARK: - składanie ekranów

/// Co okno wie poza ekranem automatu.
struct GuideColumnInput {
  var screen: OnboardingScreen
  var flow: OnboardingFlow?
  /// Test mikrofonu słucha / czeka na gest.
  var micOn = false
  /// Podgląd ostatniego wywołania hooków na sucho (pliki i liczby wpisów).
  var preview: ConnectPreview?
  var diffOpen = false
  var diffTop = 0
  var editing: String?
  var buildVault = false
}

enum GuideColumns {
  static let windowName = "guide"

  /// Nazwa małą literą; nazwy własne zostają wielką.
  static func name(_ s: String) -> String {
    let t = s.hasSuffix("→") ? String(s.dropLast()).trimmingCharacters(in: .whitespaces) : s
    return SetupColumnModel.name(t.replacingOccurrences(of: "…", with: ""))
  }

  static func stepName(_ s: OnboardingStep, betterVoice: Bool) -> String {
    if betterVoice { return "better voice" }
    switch s {
    case .welcome: return "welcome"
    case .permissions: return "permissions"
    case .microphone: return "microphone"
    case .hooks: return "hooks"
    case .sources: return "sources"
    case .card: return "card"
    case .notify: return "notifications"
    case .focus: return "focus"
    case .glauka: return "Glauka"
    case .finish: return "finish"
    }
  }

  static func make(_ i: GuideColumnInput) -> GuideColumnModel {
    let s = i.screen
    let better: Bool = { if case .betterVoice = s.body { return true }; return false }()
    let path = s.canGoBack ? [windowName, stepName(s.step, betterVoice: better)] : [windowName]
    if i.diffOpen { return diff(i, path: path) }
    let escape: GuideDo = s.canGoBack ? .onb(.event(.back))
      : (s.step == .welcome && s.link?.action == .event(.later)) ? .onb(.event(.later)) : .close
    var m = GuideColumnModel(header: WindowHeader(path: path, value: s.counter), escape: escape)
    m.lead = [AboutHelpLine(s.title, .tx)] + (s.lead.isEmpty ? [] : [AboutHelpLine(s.lead)])
    switch s.body {
    case let .rows(rows):
      if s.step == .permissions { m.lines = rows.map(permissionLine) } else { m.lines = rows.map(statusLine) }
    case let .mic(device, silent, voice): mic(&m, i, device: device, silent: silent, voice: voice)
    case let .betterVoice(pane): betterVoice(&m, pane, editing: i.editing)
    case let .command(cmd):
      m.lines = [GuideLine(id: "command", label: "install command", value: "", help: [AboutHelpLine("$ " + cmd, .tx)],
                           keys: [GuideKey(kind: .cmdC, word: "copy", act: .onb(.copy(cmd)))])]
    case let .message(msg):
      m.notes.append(message(msg))
      if let b = msg.button { m.lines.append(actionLine("a:message", b)) }
    case let .restart(list):
      m.lines = list.rows.map { r in
        GuideLine(id: "s:\(r.index)", label: r.name, value: r.display, help: [AboutHelpLine(r.command, .tx)],
                  keys: [GuideKey(kind: .cmdC, word: "copy", act: .onb(.copy(r.command)))])
      }
      if let all = list.copyAll {
        m.lines.append(GuideLine(id: "copyAll", label: "copy all commands", help: [AboutHelpLine(all, .tx)],
                                 keys: [GuideKey(kind: .cmdC, word: "copy all", act: .onb(.copy(all)))]))
      }
    case let .guide(body): guide(&m, body)
    }
    if let small = s.small { m.notes.append(AboutHelpLine(small, .dim)) }
    if let n = s.note { m.notes.append(AboutHelpLine(n, .dim)) }
    if s.step == .hooks, !better { hooks(&m, i) }
    // Ekran przewodnika: dalej i pominięcie w linii klawiszy (scena zostaje w pułapie wysokości okna).
    if case .guide = s.body {
      m.keys = [GuideKey(kind: .enter, word: name(s.primary.label), act: .onb(s.primary.action), enabled: s.primary.enabled)]
      if let l = s.link, l.action == .event(.skipTour) || l.action == .event(.later) {
        m.keys.append(GuideKey(kind: .cmdDelete, word: name(l.label), act: .onb(l.action)))
      } else if let l = s.link {
        m.lines.append(actionLine("a:link", l))
      }
      if s.step == .finish, i.buildVault {
        m.lines.append(GuideLine(id: "a:vault", label: name(SetupCopy.buildVaultButton),
                                 help: [AboutHelpLine(SetupCopy.buildVaultHint)],
                                 keys: [GuideKey(kind: .enter, word: "build your vault", act: .buildVault)]))
      }
      // `↵` należy do „next”: Enter wiersza przechodzi na klik (słowo w linii klawiszy, drugi klik w wiersz).
      for i in m.lines.indices {
        m.lines[i].keys = m.lines[i].keys.map { k in var c = k; if c.kind == .enter { c.kind = .click }; return c }
      }
      m.initialFocus = m.lines.first?.id
      return m
    }
    // Akcje ekranu jako wiersze: główna, odnośnik, cichy odnośnik pod treścią.
    var actions: [GuideLine] = []
    let primary = actionLine("a:primary", s.primary)
    if changesMac(s.primary.action) { m.main = primary.keys.first }
    actions.append(primary)
    if let l = s.smallLink { actions.append(actionLine("a:small", l)) }
    if let l = s.link {
      actions.append(l.action == .showChanges
        ? GuideLine(id: "a:diff", label: "show changes", enabled: i.preview != nil || s.diff != nil,
                    help: [AboutHelpLine("The changes to the settings file, in full. Nothing is written.")],
                    keys: [GuideKey(kind: .enter, word: "show changes", act: .diff)])
        : actionLine("a:link", l))
    }
    if s.step == .finish, i.buildVault {
      actions.append(GuideLine(id: "a:vault", label: name(SetupCopy.buildVaultButton),
                               help: [AboutHelpLine(SetupCopy.buildVaultHint)],
                               keys: [GuideKey(kind: .enter, word: "build your vault", act: .buildVault)]))
    }
    m.lines += actions
    if m.initialFocus == nil {
      m.initialFocus = s.primary.enabled ? "a:primary" : m.lines.first { $0.enabled && !$0.keys.isEmpty }?.id ?? "a:primary"
    }
    return m
  }

  // MARK: akcje

  /// Akcja zmienia coś na Macu: tylko `⌘↵` albo klik w wiersz z fokusem.
  static func changesMac(_ a: OnbAction) -> Bool {
    switch a {
    case .event(.installHooks), .event(.runHint), .event(.undo), .voice, .betterVoice(.test): return true
    default: return false
    }
  }

  static func actionLine(_ id: String, _ b: OnbButton) -> GuideLine {
    let word = name(b.label)
    let kind: GuideKeyKind = changesMac(b.action) ? .cmdEnter : .enter
    return GuideLine(id: id, label: word, enabled: b.enabled, keys: [GuideKey(kind: kind, word: word, act: .onb(b.action))])
  }

  static func message(_ m: OnbMessage) -> AboutHelpLine {
    let tone: MPTone = m.tone == .bad ? .red : m.tone == .waiting ? .amber : .tx
    return AboutHelpLine("\(m.bold) \(m.text)", tone)
  }

  /// Wiersz stanu (Claude Code, sesje, hooki i plugin w przewodniku).
  static func statusLine(_ r: OnbRow) -> GuideLine {
    var l = GuideLine(id: "r:\(r.id)", label: name(r.title), help: [AboutHelpLine(r.subtitle, r.hint ? .tx : .tx2)])
    switch r.trailing {
    case let .status(text, tone, _):
      l.value = [text.lowercased(), r.chip].compactMap { $0 }.joined(separator: " · ")
      l.tone = tone == .waiting ? .amber : tone == .bad ? .red : .tx2
    case let .button(b):
      l.value = name(b.label)
      l.tone = .amber
      l.keys = [GuideKey(kind: changesMac(b.action) ? .cmdEnter : .enter, word: name(b.label), act: .onb(b.action),
                         enabled: b.enabled)]
    case .none: break
    }
    return l
  }

}

// MARK: - klawiatura okna

enum GuideKeys {
  /// Ile wierszy zmian przewija jeden klawisz ↑↓.
  static let diffPage = 8

  /// Klawisz z okna (`SettingsPanelWindow`) → akcja. true = klawisz wzięty.
  static func route(_ k: SettingsKey, editingText: Bool, host h: GuideWindowHost) -> Bool {
    if k.isCloseWindow { h.close(); return true }
    let m = h.model
    if editingText {
      if k.name == .escape { h.run(.edit(nil)); return true }
      return false
    }
    if m.diffLines != nil {
      switch k.name {
      case .escape, .enter: if !k.isRepeat { h.run(.diff) }; return true
      case .up: h.scrollDiff(-diffPage); return true
      case .down: h.scrollDiff(diffPage); return true
      default: return k.command ? false : true
      }
    }
    let (fi, _) = m.focus(h.focusID)
    let keys = m.activeKeys(h.focusID)
    func fire(_ kind: GuideKeyKind) -> Bool {
      // Powtórzenie przytrzymanego klawisza niczego nie uruchamia.
      if k.isRepeat { return true }
      guard let key = keys.first(where: { $0.kind == kind }) else { return false }
      h.run(key.act)
      return true
    }
    switch k.name {
    case .escape:
      if !k.isRepeat { h.run(m.escape) }
      return true
    case .up, .down:
      guard !m.lines.isEmpty else { return true }
      let i = fi ?? 0
      let j = k.name == .up ? max(0, i - 1) : min(m.lines.count - 1, i + 1)
      h.setFocus(m.lines[j].id)
      return true
    case .enter: return fire(k.command ? .cmdEnter : .enter) || true
    case .space: return fire(.space) || true
    case .delete: return k.command ? (fire(.cmdDelete) || true) : true
    case .left, .right, .tab: return true
    case let .character(c):
      guard k.command, c.lowercased() == "c" else { return false }
      return fire(.cmdC)
    }
  }
}
