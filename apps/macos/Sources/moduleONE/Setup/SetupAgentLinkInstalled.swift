// Strona „Installed by modularOS”: jeden wiersz „modularos command and note” ze stanu `DaemonCLI.agentLinkStatus()`
// (tylko pliki modularOS: `installed` albo `outdated`; ścieżki w szarych wierszach) i jedno „Undo…” z arkuszem
// potwierdzenia, które cofa oba pliki. „Undo” w arkuszu zdejmuje znacznik gestu od razu (przełącznik sterowania przez
// agenta zamyka się przed usunięciem plików), potem `dockd agent-link uninstall` w tle; na końcu nowy odczyt stanu.
// Zdanie po cofnięciu mówi prawdę: „Removed.” tylko gdy nic nie zostało; plik zmieniony przez osobę zostaje ze
// ścieżką; gdy nic nie zniknęło, zdanie zaczyna się od „Nothing was removed”. Plik, który po cofnięciu został z
// ostrzeżeniem `edited`, ma własny wiersz bez „Undo…” (ponowne cofnięcie by go nie usunęło) i bez „From an older
// modularOS”, ze zdaniem o ręcznym usunięciu i „Show in Finder”. Wywołania CLI są wstrzykiwane (testy: atrapy, bez procesów).
import AppKit
import Foundation
import MOCore

final class SetupAgentLinkInstalled {
  /// Identyfikator wierszy (`SetupAction.undo`); oba wiersze cofa jedno „Undo”.
  static let rowID = "agent-link"
  /// Wiersz plików zostawionych po cofnięciu i akcja jego przycisku „Show in Finder” (niczego nie cofa).
  static let keptRowID = rowID + "|kept"
  static let revealID = rowID + "|reveal"

  struct Sources {
    /// `agent-link status --json` (nil = brak CLI usługi). Blokuje — tylko poza wątkiem głównym.
    var status: () -> (() -> Result<AgentLinkState, DaemonCLIFailure>)? = {
      HooksMonitor.shared.cli.map { c in { c.agentLinkStatus() } }
    }
    /// `agent-link uninstall --json` (nil = brak CLI usługi). Blokuje — tylko poza wątkiem głównym.
    var uninstall: () -> (() -> Result<HooksDocument, DaemonCLIFailure>)? = {
      HooksMonitor.shared.cli.map { c in { c.agentLink(.uninstall(dryRun: false, expect: nil)) } }
    }
    /// Wątek tła i powrót na główny (testy: od razu).
    var background: (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }
    var main: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }
    /// „Show in Finder”: okno Findera z zaznaczonymi plikami (testy: atrapa).
    var reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
  }

  private(set) var state: AgentLinkState?
  private(set) var confirming = false
  private(set) var busy = false
  private(set) var message: String?
  /// Pełne ścieżki plików, które ostatnie cofnięcie zostawiło (ostrzeżenie `edited`).
  private(set) var kept: Set<String> = []
  private let storage: FlagStorage
  private let sources: Sources
  /// Po każdej zmianie (okno przebudowuje stronę).
  var changed: () -> Void = {}

  init(storage: FlagStorage = UserDefaults.standard, sources: Sources = Sources()) {
    self.storage = storage
    self.sources = sources
  }

  func load() {
    guard let status = sources.status() else { return }
    sources.background { [weak self] in
      let r = status()
      self?.sources.main {
        guard let self else { return }
        if case let .success(s) = r { self.state = s }
        self.changed()
      }
    }
  }

  /// Wiersze strony: tylko pliki modularOS (cudzy plik i brak pliku nie są „zainstalowane przez modularOS”). Jeden wiersz
  /// na oba pliki, bo jedno „Undo…” cofa oba. Pliki zostawione przez ostatnie cofnięcie (zmienione przez osobę) mają
  /// osobny wiersz bez „Undo…”.
  var rows: [SetupInstalledVM.Row] {
    guard let s = state else { return [] }
    let ours = [(s.command, s.commandPath), (s.note, s.notePath)].filter { $0.0 == "installed" || $0.0 == "outdated" }
    // Zostawiony = wciąż `outdated` pod tą samą ścieżką; po ponownym „Set up…” plik jest znowu `installed`.
    func isLeft(_ f: (String, String?)) -> Bool { f.0 == "outdated" && (f.1.map { kept.contains($0) } ?? false) }
    let left = ours.filter(isLeft)
    let undoable = ours.filter { !isLeft($0) }
    var out: [SetupInstalledVM.Row] = []
    if !undoable.isEmpty {
      let paths = undoable.compactMap { $0.1 }.map { ConnectPreview.tilde($0) }
      out.append(SetupInstalledVM.Row(id: "\(Self.rowID)|both", what: AgentCopy.installedRow,
                                      when: undoable.contains { $0.0 == "outdated" } ? AgentCopy.installedOlder : "",
                                      canUndo: true, copy: "", detail: paths.isEmpty ? nil : paths.joined(separator: "\n")))
    }
    let leftPaths = left.compactMap { $0.1 }
    if !leftPaths.isEmpty {
      out.append(SetupInstalledVM.Row(id: Self.keptRowID, what: AgentCopy.installedRow, when: "", canUndo: false, copy: "",
                                      detail: (leftPaths.map { ConnectPreview.tilde($0) }
                                        + [AgentCopy.installedKeptRow(leftPaths.count)]).joined(separator: "\n")))
    }
    return out
  }

  /// Pliki, które cofnięcie zostawiło: ostrzeżenie `edited` przy pliku, którego nie usunięto.
  static func keptPaths(_ d: HooksDocument) -> [String] {
    let edited = d.warnings.filter { $0.code == "edited" }
    return d.files.filter { f in
      f.status != .delete && edited.contains { w in w.path.map { $0 == f.path } ?? (w.message ?? "").hasPrefix(f.path + " ") }
    }.map(\.path)
  }

  /// Zdanie po udanym `agent-link uninstall`: pliki z ostrzeżeniem `edited` zostały na dysku. Plik rozpoznaje pole
  /// `path` ostrzeżenia (starsza usługa bez pola: początek komunikatu). „Removed…” tylko wtedy, gdy coś zniknęło.
  static func undoMessage(_ d: HooksDocument) -> String {
    let kept = keptPaths(d).map { ConnectPreview.tilde($0) }
    let removed = d.files.contains { $0.status == .delete }
    if !removed { return kept.isEmpty ? AgentCopy.installedUndoNothing : AgentCopy.installedUndoNoneRemoved(kept) }
    return kept.isEmpty ? AgentCopy.installedUndoDone : AgentCopy.installedUndoKept(kept)
  }

  /// Akcja strony dotycząca tych wierszy (inne zostają dla rejestru instalatora): true = obsłużona.
  func handle(_ a: SetupAction) -> Bool {
    switch a {
    case .undo(Self.revealID):
      let left = rows.contains { $0.id == Self.keptRowID }
      if left { sources.reveal(kept.sorted().map { URL(fileURLWithPath: $0) }) }
      return true
    case let .undo(rid) where rid.hasPrefix(Self.rowID + "|"):
      guard !busy else { return true }
      confirming = true
      message = nil
      changed()
      return true
    case .cancelUndo where confirming:
      confirming = false
      changed()
      return true
    case .confirmUndo where confirming:
      confirming = false
      runUndo()
      return true
    default:
      return false
    }
  }

  private func runUndo() {
    // Przełącznik zamyka się od razu, zanim cokolwiek zostanie usunięte.
    AgentSwitch(storage: storage).installedByGesture = false
    log("setup.agent-link.undo")
    guard let uninstall = sources.uninstall() else {
      message = AgentCopy.installedUndoFailed
      changed()
      return
    }
    busy = true
    changed()
    sources.background { [weak self] in
      let r = uninstall()
      self?.sources.main {
        guard let self else { return }
        self.busy = false
        if case let .success(d) = r, d.result == .uninstalled || d.result == .nothingToRemove {
          self.message = Self.undoMessage(d)
          self.kept = Set(Self.keptPaths(d))
        } else {
          self.message = AgentCopy.installedUndoFailed
        }
        self.changed()
        self.load()
      }
    }
  }

  /// Dokleja wiersze, arkusz i zdanie do modelu strony.
  func apply(to vm: inout SetupInstalledVM) {
    vm.rows = rows + vm.rows
    if confirming {
      let paths = [state?.commandPath, state?.notePath].compactMap { $0 }.map { ConnectPreview.tilde($0) }
      vm.confirm = (AgentCopy.installedUndoWhat, [])
      vm.confirmLead = AgentCopy.installedUndoLead(paths)
      vm.confirmWarning = AgentCopy.installedUndoWarning
    }
    if busy { vm.busy = true }
    if let m = message { vm.message = m }
  }
}
