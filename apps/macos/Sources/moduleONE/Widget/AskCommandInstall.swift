// Etap 4: „Install /ask” — stan i kliki (`AskCommandModel`, MOCore) z prawdziwym CLI usługi (`HooksMonitor.shared.cli`)
// i trasą `agent/settings` panelu People. Jeden egzemplarz dla trzech miejsc: People pod wcięciem
// (`RightSurfacePeopleView.askRow`), wiersz „/ask in Claude” w Settings › Multiplayer (`MultiplayerAgentAnswerSection`)
// i polecenie `modularos` (`do ask.install`, `do ask.uninstall`, `get ask.command` w `AppOpsSettingsBackend`).
import Foundation
import MOCore
import SwiftUI

final class AskCommandInstall: ObservableObject {
  static let shared = AskCommandInstall()

  @Published private(set) var phase: AskCommandModel.Phase = .unknown
  private lazy var model: AskCommandModel = {
    let m = AskCommandModel(deps: AskCommandModel.Deps(
      askLink: { c in HooksMonitor.shared.cli.map { $0.askLink(c) } },
      commandInstalled: {
        guard let cli = HooksMonitor.shared.cli, case let .success(s) = cli.agentLinkStatus() else { return nil }
        return s.command == "installed" || s.command == "outdated"
      },
      installCommand: {
        guard let cli = HooksMonitor.shared.cli, case .success = cli.agentLink(.install(dryRun: false, expect: nil)) else { return false }
        return true
      },
      agentAsks: { on, done in RightSurfaceStore.shared.people.setAgentAsks(on) { ok in DispatchQueue.main.async { done(ok) } } },
      background: { DispatchQueue.global(qos: .userInitiated).async(execute: $0) },
      main: { DispatchQueue.main.async(execute: $0) }))
    m.changed = { [weak self, weak m] in
      guard let self, let m else { return }
      self.phase = m.phase
    }
    return m
  }()

  private init() {}

  func refresh() { model.refresh() }
  func install(done: ((Bool) -> Void)? = nil) { model.install(done: done) }
  func uninstall(force: Bool = false, done: ((Bool) -> Void)? = nil) { model.uninstall(force: force, done: done) }
  /// `get ask.command` (w tle; nil = nie wiadomo).
  func commandWord(_ done: @escaping (String?) -> Void) { model.commandWord(done) }
}
