// Treść stron „What modularOS may do”, „Your vault” i „Installed by modularOS” (oraz arkusza vaulta, potwierdzenia
// cofnięcia i ekranu bez silnika) jako czyste dane z `SetupViewState` (`SetupColumnModel.make`). Do czasu przepisania
// tych stron okno w nowym wyglądzie rysuje je wprost z tych danych (`SetupClassicPages`): wiersz z opisem zawsze
// widocznym i z przyciskiem dla każdej akcji, bez fokusu wiersza i bez legendy klawiszy. Strona This Mac ma własny
// model (`SetupClassicMacModel`). `SetupColumnModel.name` woła też stary przewodnik (`GuideColumn`). Teksty po angielsku.
import AppKit
import MOCore
import SwiftUI

/// Nawigacja okna (bez zapisu i bez skutków na Macu).
enum SetupNav: Equatable {
  case focus(String)
  case back
  case close
  /// Wiersz w edycji tekstu (`nil` kończy edycję).
  case edit(String?)
}

/// Stan nawigacji okna: wiersz w edycji tekstu (nazwa vaulta). Okno nie ma ekranu kroku ani fokusu wiersza jako
/// warunku akcji: każda akcja to przycisk.
struct SetupColumn: Equatable {
  var focus: String?
  /// Wiersz w edycji tekstu (nazwa vaulta).
  var editing: String?

  mutating func apply(_ n: SetupNav) {
    switch n {
    case let .focus(id):
      if id != focus { editing = nil }
      focus = id
    case .back: editing = nil
    case .close: break
    case let .edit(id): editing = id
    }
  }

  /// Otwarcie strony (z paska bocznego albo z zewnątrz okna).
  mutating func openPage() {
    focus = nil
    editing = nil
  }
}

/// Rodzaj akcji wiersza (porządek przycisków; okno nie pokazuje klawiszy).
enum SetupKeyKind: String, Equatable {
  case enter = "↵", cmdEnter = "⌘↵", space = "space", cmdDelete = "⌘⌫", cmdPeriod = "⌘.", cmdC = "⌘C", cmdQ = "⌘Q"
  /// Pozycja tylko do kliknięcia.
  case click = ""
}

struct SetupKey: Equatable {
  var kind: SetupKeyKind
  var word: String
  var action: SetupAction
  var enabled = true
}

/// Wiersz kolumny.
struct SetupLine: Equatable {
  var id: String
  var label: String
  var value = ""
  var tone: MPTone = .tx2
  var enabled = true
  /// Opis wiersza, zawsze widoczny (pełne zdania, ścieżki i polecenia w całości).
  var help: [AboutHelpLine] = []
  var keys: [SetupKey] = []
  /// Wiersz w edycji: pole tekstu (wartość początkowa) i zapis.
  var field: String?
}

/// Treść ekranu.
struct SetupScreenModel: Equatable {
  var header: WindowHeader
  /// Zdania nad wierszami.
  var lead: [AboutHelpLine] = []
  var lines: [SetupLine] = []
  /// Zdania pod wierszami.
  var notes: [AboutHelpLine] = []
  /// Zdania stale pod stroną (np. co trafia do autorów).
  var footer: [AboutHelpLine] = []
  /// Przyciski ekranu (anulowanie arkusza, potwierdzenie cofnięcia).
  var keys: [SetupKey] = []
  /// Akcja anulowania ekranu (arkusz, cofnięcie): stoi też wśród przycisków ekranu.
  var escape: SetupAction?
}

// MARK: - składanie ekranów

enum SetupColumnModel {
  static func make(_ s: SetupViewState) -> SetupScreenModel {
    if s.noEngine { return noEngine() }
    if s.vaultSheet != nil, let v = s.vaultSheet { return vaultSheet(v, page: s.page) }
    if s.page == .installed, let c = s.installed.confirm {
      return undo(what: c.what, commands: c.commands, warning: s.installed.confirmWarning, busy: s.installed.busy)
    }
    return page(s)
  }

  // MARK: nazwy i stany

  /// Nazwa wiersza małą literą; nazwy własne zostają wielką.
  static func name(_ title: String) -> String {
    let proper = ["Claude", "Apple", "Homebrew", "Python", "Obsidian", "Gmail", "Google", "WhatsApp", "GitHub", "Full",
                  "Codex", "Interview", "Slack", "Telegram", "iMessage", "Source"]
    guard let first = title.split(separator: " ").first.map(String.init), let c = title.first else { return title }
    if proper.contains(where: { first.hasPrefix($0) }) && first != "Source" { return title }
    if first.count > 1, first.dropFirst().contains(where: \.isUppercase) { return title }
    return c.lowercased() + title.dropFirst()
  }

  static func pageName(_ p: SetupPage) -> String {
    switch p {
    case .permissions: return "permissions"
    case .mac: return "your Mac"
    case .vault: return "your vault"
    case .installed: return "installed"
    }
  }

  // MARK: przyciski → klawisze

  /// Akcja zmienia coś na Macu (krok, usługa, hooki, zgody, przepięcie, vault, cofnięcie): uruchamia ją wyłącznie
  /// świadome kliknięcie przycisku (bez skrótu, bez roli domyślnej, bez fokusu klawiatury).
  static func changesMac(_ a: SetupAction) -> Bool {
    switch a {
    case .fix, .run, .fixEverything, .openTerminal, .confirmSwitch, .revertSwitch, .confirmUndo, .startBuilder,
         .continueConsents, .sheetSave:
      return true
    default: return false
    }
  }

  static func kind(_ a: SetupAction) -> SetupKeyKind {
    if changesMac(a) { return .cmdEnter }
    switch a {
    case .keepSourceBuild, .skipPluginOn, .cancelSwitch, .cancelUndo, .sheetCancel, .removeFolder: return .cmdDelete
    case .stop, .stopBuilder: return .cmdPeriod
    case .copy: return .cmdC
    case .quitThisCopy: return .cmdQ
    case .hideDrawer: return .click
    default: return .enter
    }
  }

  /// Przyciski wiersza jako dane akcji (każdy zostaje przyciskiem).
  static func keys(_ buttons: [SetupButtonVM]) -> [SetupKey] {
    var out: [SetupKey] = []
    for b in buttons {
      var k = kind(b.action)
      if k != .click, out.contains(where: { $0.kind == k }) { k = .click }
      out.append(SetupKey(kind: k, word: b.label.replacingOccurrences(of: "…", with: "").lowercased(), action: b.action,
                          enabled: b.enabled))
    }
    return out
  }

  // MARK: strona

  static func page(_ s: SetupViewState) -> SetupScreenModel {
    switch s.page {
    case .permissions: return permissions(s.permissions)
    case .mac: return SetupScreenModel(header: header(.mac))
    case .vault: return vault(s.vault)
    case .installed: return installed(s.installed)
    }
  }

  static func header(_ p: SetupPage, value: String = "", step: String? = nil) -> WindowHeader {
    WindowHeader(path: ["set up", pageName(p)] + (step.map { [$0] } ?? []), value: value)
  }

  static func permissions(_ vm: SetupPermissionsVM) -> SetupScreenModel {
    var m = SetupScreenModel(header: header(.permissions, value: "\((vm.tech + vm.data).filter(\.on).count) on"))
    m.lead = [AboutHelpLine(SetupCopy.consentsSubtitle, .dim)]
    if let e = vm.loadError {
      m.notes = [AboutHelpLine(e, .tx)]
      return m
    }
    func line(_ f: SetupPermissionsVM.Field) -> SetupLine {
      var l = SetupLine(id: "consent:" + f.id.rawValue, label: name(f.title))
      l.enabled = f.enabled
      if !f.enabled {
        l.value = "not in this build"
        l.tone = .dim
      } else {
        l.value = f.doneInTerminal ? "done in Terminal" : f.on ? "on" : "off"
        l.tone = f.on ? .tx2 : .dim
        l.keys = [SetupKey(kind: .space, word: f.on ? "turn off" : "turn on", action: .toggleConsent(f.id, !f.on))]
      }
      l.help = [AboutHelpLine(f.body)]
      if f.advanced { l.help.append(AboutHelpLine(f.enabled ? SetupCopy.advanced : SetupCopy.whatsAppNotInBuild, .dim)) }
      return l
    }
    for f in vm.tech { m.lines.append(line(f)) }
    for f in vm.data {
      m.lines.append(line(f))
      guard f.id == .files, f.on else { continue }
      for p in vm.folders {
        var l = SetupLine(id: "folder:" + p, label: SetupFormat.tilde(p), value: vm.missingFolders.contains(p) ? "missing" : "folder")
        l.tone = vm.missingFolders.contains(p) ? .red : .dim
        l.help = [AboutHelpLine(SetupFormat.tilde(p), .tx)]
        if vm.missingFolders.contains(p) { l.help.append(AboutHelpLine(SetupCopy.folderMissing, .red)) }
        l.keys = [SetupKey(kind: .cmdDelete, word: "remove", action: .removeFolder(p))]
        m.lines.append(l)
      }
      var add = SetupLine(id: "add-folder", label: SetupCopy.addFolder.lowercased(),
                          value: "\(vm.folders.count) of \(SetupFolderRule.maxFolders)")
      add.enabled = vm.folders.count < SetupFolderRule.maxFolders
      add.keys = [SetupKey(kind: .enter, word: "choose", action: .addFolder, enabled: add.enabled)]
      if let e = vm.folderError { add.help = [AboutHelpLine(e, .red)] }
      m.lines.append(add)
    }
    var cont = SetupLine(id: "continue", label: "continue", value: vm.saving ? "saving…" : "")
    cont.keys = [SetupKey(kind: .cmdEnter, word: "save and continue", action: .continueConsents, enabled: !vm.saving)]
    m.lines.append(cont)
    m.notes = [AboutHelpLine(SetupCopy.unavailableSources.joined(separator: ", ") + ": " + SetupCopy.notAvailableYet.lowercased(), .dim)]
    // Zdanie o tym, co trafia do autorów (raporty użycia i błędów), stoi stale pod wierszami poza przewijaniem, przy
    // każdym fokusie, jak dawniej pod zgodami; nie tylko w pomocy „continue”.
    m.footer = [AboutHelpLine(SetupCopy.consentsFooter)]
    if let n = vm.note { m.notes.insert(AboutHelpLine(n, .tx), at: 0) }
    if let e = vm.folderError { m.notes.insert(AboutHelpLine(e, .red), at: 0) }
    return m
  }

  // MARK: Your vault

  static func vault(_ vm: SetupVaultVM) -> SetupScreenModel {
    var m = SetupScreenModel(header: header(.vault))
    func sourceLine(_ r: SetupRowVM) -> SetupLine {
      // Źródło budowniczego: włączone, do połączenia albo wyłączone (zdanie w pomocy).
      let (v, t): (String, MPTone) = r.level == .ok ? ("on", .tx2) : r.level == .warn ? ("to connect", .amber) : ("off", .dim)
      var l = SetupLine(id: r.id, label: name(r.title), value: v, tone: t)
      l.enabled = !r.dimmed
      l.help = [AboutHelpLine(r.detail)]
      l.keys = keys(r.buttons)
      return l
    }
    func stageLine(_ st: SetupStageVM) -> SetupLine {
      SetupLine(id: st.id, label: st.agent, value: st.trailing.lowercased(), tone: st.running ? .copper : st.level == .ok ? .tx2 : .dim,
                help: [AboutHelpLine(st.detail)])
    }
    switch vm.mode {
    case .sources:
      m.header.value = "not started"
      m.lead = [AboutHelpLine(SetupCopy.act2Title, .tx), AboutHelpLine(SetupCopy.builderLead, .dim)]
      m.lines = vm.sources.map(sourceLine)
      m.lines.append(SetupLine(id: "permissions", label: pageName(.permissions),
                               keys: [SetupKey(kind: .enter, word: "open", action: .page(.permissions))]))
      var start = SetupLine(id: "start", label: name(SetupCopy.start), help: [AboutHelpLine(SetupCopy.planLimits)])
      start.enabled = vm.canStart
      if let b = vm.startBlocked { start.help.insert(AboutHelpLine(b, .amber), at: 0) }
      start.keys = [SetupKey(kind: .cmdEnter, word: "start", action: .startBuilder, enabled: vm.canStart)]
      m.lines.append(start)
      if vm.connectorsNeeded { m.notes.append(AboutHelpLine(SetupCopy.connectorsHow, .tx)) }
    case .running:
      m.header.value = "building"
      m.lead = [AboutHelpLine(SetupCopy.buildingTitle, .tx), AboutHelpLine(SetupCopy.watchTheDots, .dim)]
      m.lines = vm.stages.map(stageLine)
      m.keys = [SetupKey(kind: .cmdPeriod, word: "stop", action: .stopBuilder)]
      m.notes.append(AboutHelpLine("You can close this window. The agents keep working in Obsidian; Stop pauses them after the current step.", .dim))
    case .drafts:
      m.header.value = "drafts"
      m.lead = [AboutHelpLine(SetupCopy.reviewTitle, .tx), AboutHelpLine(SetupCopy.nothingFinal, .dim),
                AboutHelpLine(vm.totals.map { "\($0.1) \($0.0.lowercased())" }.joined(separator: " · "), .tx2)]
      m.lines = vm.stages.map(stageLine)
      m.lines.append(SetupLine(id: "open-obsidian", label: name(SetupCopy.openInObsidian),
                               keys: [SetupKey(kind: .enter, word: "open", action: .openObsidian)]))
      m.lines.append(SetupLine(id: "build-again", label: name(SetupCopy.buildAgain),
                               keys: [SetupKey(kind: .cmdEnter, word: "build again", action: .startBuilder)]))
      m.notes.append(AboutHelpLine(SetupCopy.reviewHow, .dim))
    }
    if let msg = vm.message { m.notes.insert(AboutHelpLine(msg, .tx), at: 0) }
    return m
  }

  // MARK: Installed i cofnięcie

  static func installed(_ vm: SetupInstalledVM) -> SetupScreenModel {
    var m = SetupScreenModel(header: header(.installed))
    m.lead = [AboutHelpLine(SetupCopy.whatInstalledLead, .dim)]
    m.lines = vm.rows.map { r in
      var l = SetupLine(id: r.id, label: r.what, value: r.when)
      l.help = r.copy.isEmpty ? [AboutHelpLine("No command to copy.", .dim)] : r.copy.components(separatedBy: "\n").map { AboutHelpLine($0, .tx) }
      if !r.copy.isEmpty { l.keys.append(SetupKey(kind: .cmdC, word: "copy command", action: .copy(r.copy))) }
      if r.canUndo { l.keys.append(SetupKey(kind: .enter, word: "undo", action: .undo(r.id), enabled: !vm.busy)) }
      return l
    }
    if vm.rows.isEmpty { m.notes.append(AboutHelpLine(SetupCopy.nothingInstalled, .tx)) }
    if let msg = vm.message { m.notes.append(AboutHelpLine(msg, .tx)) }
    if !vm.rows.isEmpty { m.notes.append(AboutHelpLine(SetupCopy.undoOrder, .dim)) }
    m.notes.append(AboutHelpLine(SetupCopy.neverDeleted, .dim))
    return m
  }

  static func undo(what: String, commands: [String], warning: String?, busy: Bool) -> SetupScreenModel {
    var m = SetupScreenModel(header: WindowHeader(path: ["set up", pageName(.installed), name(SetupCopy.undoConfirmTitle)]))
    m.lead = [AboutHelpLine(what, .tx), AboutHelpLine("modularOS will run exactly this:", .tx2)]
    m.lead += commands.isEmpty ? [AboutHelpLine("No command is needed; modularOS only updates its list.", .dim)]
      : commands.map { AboutHelpLine("$ " + $0, .tx) }
    if let w = warning { m.lead.append(AboutHelpLine(w, .amber)) }
    m.notes = [AboutHelpLine(SetupCopy.neverDeleted, .dim)]
    m.keys = [SetupKey(kind: .cmdEnter, word: SetupCopy.undoConfirmRun.lowercased(), action: .confirmUndo, enabled: !busy),
              SetupKey(kind: .cmdDelete, word: SetupCopy.cancel.lowercased(), action: .cancelUndo)]
    m.escape = .cancelUndo
    return m
  }

  // MARK: wybór vaulta

  static func vaultSheet(_ v: SetupVaultSheetVM, page: SetupPage) -> SetupScreenModel {
    var m = SetupScreenModel(header: WindowHeader(path: ["set up", pageName(page), "vault"]))
    var kind = SetupLine(id: "vault-kind", label: "vault", value: v.createNew ? "new" : "one I have")
    kind.help = [AboutHelpLine(v.createNew ? SetupCopy.createVault : SetupCopy.useExistingVault, .tx)]
    kind.keys = [SetupKey(kind: .space, word: "change", action: .sheetMode(!v.createNew))]
    m.lines = [kind]
    if v.createNew {
      var n = SetupLine(id: "vault-name", label: name(SetupCopy.vaultName), value: v.name, field: v.name)
      n.help = v.path.isEmpty ? [] : [AboutHelpLine(SetupFormat.tilde(v.path), .tx)]
      n.keys = [SetupKey(kind: .enter, word: "edit", action: .nav(.edit("vault-name")))]
      m.lines.append(n)
    } else {
      var f = SetupLine(id: "vault-folder", label: "folder", value: v.existingPath.isEmpty ? "none" : SetupFormat.tilde(v.existingPath))
      f.help = v.existingPath.isEmpty ? [AboutHelpLine("No folder chosen.", .dim)] : [AboutHelpLine(SetupFormat.tilde(v.existingPath), .tx)]
      f.keys = [SetupKey(kind: .enter, word: SetupCopy.chooseFolder.replacingOccurrences(of: "…", with: "").lowercased(), action: .sheetChooseFolder)]
      m.lines.append(f)
    }
    var use = SetupLine(id: "vault-use", label: name(SetupCopy.useThisVault))
    use.enabled = !v.path.isEmpty && v.error == nil
    use.help = v.path.isEmpty ? [] : [AboutHelpLine(SetupFormat.tilde(v.path), .tx)]
    use.keys = [SetupKey(kind: .cmdEnter, word: "use this vault", action: .sheetSave, enabled: use.enabled)]
    m.lines.append(use)
    m.notes = v.warnings.map { AboutHelpLine($0, .amber) } + (v.error.map { [AboutHelpLine($0, .red)] } ?? [])
    m.notes.append(AboutHelpLine(v.warnings.contains(SetupVaultDefault.warning(.iCloud)) ? SetupCopy.vaultICloud : SetupCopy.vaultLocal, .dim))
    m.keys = [SetupKey(kind: .cmdDelete, word: SetupCopy.cancel.lowercased(), action: .sheetCancel)]
    m.escape = .sheetCancel
    return m
  }

  static func noEngine() -> SetupScreenModel {
    var m = SetupScreenModel(header: WindowHeader(path: ["set up"]))
    m.lead = [AboutHelpLine(SetupCopy.noEngine, .tx)]
    var l = SetupLine(id: "update", label: "update command")
    l.help = [AboutHelpLine(SetupCopy.updateLine, .tx)]
    l.keys = [SetupKey(kind: .cmdC, word: "copy command", action: .copy(SetupCopy.updateLine))]
    m.lines = [l]
    return m
  }
}

// MARK: - stary przewodnik

/// Zdania w kolumnie starego przewodnika (`OnboardingView`), od kolumny znaku, zawijane, nigdy ucięte.
struct SetupTextLines: View {
  let lines: [AboutHelpLine]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(lines.enumerated()), id: \.offset) { _, h in
        Text(verbatim: h.text).font(SurfaceUI.body()).foregroundStyle(MPSurface.color(h.tone))
          .lineSpacing(SurfaceUI.bodyLineSpacing).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
    }
    .padding(.leading, SurfaceTokens.signColumn)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - format

enum SetupFormat {
  /// Katalog domowy do skracania ścieżek (uprząż zrzutów podstawia katalog demo).
  static var home = NSHomeDirectory()

  /// Ścieżka w domu jako `~/…` (bez nazwy użytkownika w oknie i na zrzutach).
  static func tilde(_ p: String, home: String = SetupFormat.home) -> String {
    guard !home.isEmpty, p == home || p.hasPrefix(home + "/") else { return p }
    // iCloud Drive po ludzku: „iCloud Drive › Notes” zamiast ~/Library/Mobile Documents/com~apple~CloudDocs/Notes.
    let icloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
    if p == icloud { return "iCloud Drive" }
    if p.hasPrefix(icloud + "/") {
      return "iCloud Drive › " + p.dropFirst(icloud.count + 1).split(separator: "/").joined(separator: " › ")
    }
    return "~" + p.dropFirst(home.count)
  }

  /// Ścieżka bez łamania w środku (twarde spacje, łącznik słów po „/”): „~/Vaults/My vault” w jednej linii.
  static func unbreakable(_ p: String) -> String {
    p.replacingOccurrences(of: " ", with: "\u{00A0}").replacingOccurrences(of: "/", with: "/\u{2060}")
  }

  /// „About 1–2 min” z widełek kroku.
  static func minutes(_ r: ClosedRange<Int>) -> String {
    if r.upperBound <= 0 { return "A few seconds" }
    if r.lowerBound == r.upperBound { return "About \(r.lowerBound) min" }
    return "About \(r.lowerBound)–\(r.upperBound) min"
  }
}
