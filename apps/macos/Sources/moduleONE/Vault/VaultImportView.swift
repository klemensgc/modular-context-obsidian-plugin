// Sejf: ekran „import” okna „secrets” — 1) wybór pliku, 2) podgląd (nazwa, rodzaj, długość; nigdy wartość; nic nie
// zaznaczone z góry), 3) zapis przez `VaultController.addImported` (⌘↵ albo drugi klik), 4) wynik i pytanie o plik
// eksportu („delete file” rozważnie, pełna ścieżka w pomocy wiersza). Plik czytany z miejsca, gdzie leży (.1pux przez
// `unzip -p`), niekopiowany i nielogowany; po zapisie podgląd jest zerowany.
import AppKit
import MOCore
import SwiftUI

enum VaultImportScreen {
  static let filters: [(ImportFilter, String)] = [(.all, "all"), (.apiKeysAndTokens, "API keys and tokens"), (.logins, "logins"),
                                                   (.notes, "notes")]

  static func pickFile() -> URL? {
    let p = NSOpenPanel()
    p.allowsMultipleSelection = false; p.canChooseDirectories = false
    p.message = "Choose a 1Password (.1pux, .csv) or Bitwarden (.json, .csv) export"
    guard Modals.run(p) == .OK else { return nil }
    return p.url
  }

  static func layout(_ m: VaultWindowModel) -> VaultLayout {
    let s = m.importing
    var items: [VaultItem] = []
    var fallback: String?
    if let e = s.error { items += [.part(.sign("!", e, .failed)), .part(.gap)] }
    if let p = s.preview {
      let shown = p.items.filter { s.filter.matches($0) }
      items.append(.part(.note("\(p.format.sourceName) · \(p.items.count) items. Nothing is selected for you.", .value)))
      items.append(.part(.gap))
      items.append(.row(VaultRow("imp:filter", "show", value: filters.first { $0.0 == s.filter }?.1 ?? "all", verb: "change")))
      for it in shown {
        let on = s.selection.ids.contains(it.id)
        var v = "\(it.kind.rawValue) · \(it.valueLength) chars"
        if it.alreadyInSecrets { v = "already in Secrets" }
        items.append(.row(VaultRow("imp:item:\(it.id)", it.proposedName, value: v, tone: it.alreadyInSecrets ? .muted : .value,
                                   name: true, verb: on ? "unselect" : "select", mark: on ? "✓" : "")))
      }
      if let skipped = p.skippedSummary { items.append(.part(.note(skipped, .muted))) }
      items.append(.part(.gap))
      items.append(.row(VaultRow("imp:all", "select all shown", verb: "select")))
      let n = s.selection.ids.count
      items.append(.row(VaultRow("imp:commit", "import \(n) selected", deliberate: true,
                                 help: n == 0 ? "" : "Adds \(n) secrets to Secrets. Names already in Secrets are skipped.",
                                 enabled: n > 0, verb: "import")))
      items.append(.row(VaultRow("imp:cancel", VaultCopy.cancel.lowercased(), verb: "cancel")))
      fallback = shown.first.map { "imp:item:\($0.id)" }
    } else {
      items.append(.part(.note("Export only what your agents need, then pick the file here. The file is read where it is "
                               + "and is not copied. Delete the export when you are done.", .value)))
      if let r = s.result { items += [.part(.gap), .part(.sign("✓", r, .value))] }
      if let url = s.exportURL {
        items += [.part(.gap), .part(.title(VaultCopy.deleteExportTitle)), .part(.note(VaultCopy.deleteExportBody, .value))]
        items.append(.row(VaultRow("imp:keep", "keep " + url.lastPathComponent, verb: "keep")))
        items.append(.row(VaultRow("imp:delete", VaultCopy.deleteFile.lowercased(), tone: .failed, deliberate: true,
                                   help: url.path, verb: "delete")))
        fallback = "imp:keep"
      } else {
        items.append(.part(.gap))
        items.append(.row(VaultRow("imp:choose", "choose file…", verb: "choose")))
      }
    }
    let value = s.preview == nil ? "" : "\(s.selection.ids.count) selected"
    return VaultLayout(header: WindowHeader(path: [VaultScreens.windowName, "import"], value: value), items: items,
                       fallback: fallback)
  }

  static func perform(_ id: String, _ m: VaultWindowModel) {
    let c = m.controller
    let existing = Set(c.store.records.map(\.name))
    if id.hasPrefix("imp:item:"), let n = Int(id.dropFirst(9)) {
      m.importing.selection.set(n, !m.importing.selection.ids.contains(n)); return
    }
    switch id {
    case "imp:choose":
      guard let url = m.pickFile() else { return }
      m.importing.error = nil; m.importing.result = nil
      do {
        let data = try ImportGuard.load(url: url)
        m.importing.preview = try VaultImporter.preview(data: data, existingNames: existing, unzip: OnePux.reader(path: url.path))
        m.importing.selection = ImportSelection()
        m.importing.pickedURL = url; m.importing.exportURL = nil
        m.nav = VaultNav()
        log("secrets.import preview")
      } catch let e as ImportError {
        m.importing.error = e.message; log("secrets.import refused code=\(e.code)")
      } catch {
        m.importing.error = "Couldn't read this file."; log("secrets.import refused code=read")
      }
    case "imp:filter":
      let i = filters.firstIndex { $0.0 == m.importing.filter } ?? 0
      m.importing.filter = filters[(i + 1) % filters.count].0
    case "imp:all":
      if let p = m.importing.preview { m.importing.selection.selectAllShown(p, filter: m.importing.filter) }
    case "imp:commit":
      guard let p = m.importing.preview else { return }
      let r = VaultImporter.commit(p, selection: m.importing.selection, existingNames: existing) { c.addImported($0) }
      let url = m.importing.pickedURL
      m.importing = VaultImportState(result: r.summary, exportURL: url)
      m.nav = VaultNav()
    case "imp:cancel":
      m.importing = VaultImportState()
      m.nav = VaultNav()
    case "imp:keep":
      m.importing.exportURL = nil; log("secrets.import export kept")
      m.nav = VaultNav()
    case "imp:delete":
      guard let url = m.importing.exportURL else { return }
      // Na stałe (nie do Kosza — w Koszu jawne hasła leżałyby dalej). Ścieżka nie trafia do logu.
      do {
        try FileManager.default.removeItem(at: url)
        m.importing.result = (m.importing.result.map { $0 + " " } ?? "") + "Export file deleted."
        log("secrets.import export deleted")
      } catch {
        m.importing.error = "Couldn't delete the file. Delete it in Finder and empty the Trash."
        log("secrets.import export delete failed")
      }
      m.importing.exportURL = nil
      m.nav = VaultNav()
    default: break
    }
  }
}
