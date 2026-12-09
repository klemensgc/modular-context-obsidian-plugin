// Strona „Installed by modularOS”: wiersze polecenia `modularos` i notki dla Claude ze stanu `agent-link status`
// i „Undo…” przez przyciski modelu strony (te same akcje, które wysyła kliknięcie): arkusz potwierdzenia, znacznik
// gestu zdjęty przed usunięciem plików, potem `agent-link uninstall` i nowy odczyt. „Cancel” niczego nie zmienia.
// Atrapy CLI, bez procesów i bez prawdziwych ustawień.
import Foundation
import Testing
@testable import MOCore
@testable import moduleONE

private final class Mem: FlagStorage {
  var d: [String: Any] = [:]
  func object(forKey k: String) -> Any? { d[k] }
  func set(_ v: Any?, forKey k: String) { d[k] = v }
  func removeObject(forKey k: String) { d[k] = nil }
}

private final class Fake {
  var installed = true
  var calls: [String] = []
  var gestureAtUninstall: Bool?
  /// Notka zmieniona przez osobę: `uninstall` zostawia ją z ostrzeżeniem `edited`.
  var noteEdited = false
  /// Skrypt też zmieniony: nic nie znika (`nothing-to-remove`), ostrzeżenia z polem `path`.
  var commandEdited = false
  var revealed: [[String]] = []
}

private func page(_ a: SetupAgentLinkInstalled) -> SetupClassicInstalledPage {
  var vm = SetupInstalledVM()
  a.apply(to: &vm)
  return SetupClassicInstalledModel.make(vm)
}

private func make(_ fake: Fake, _ flags: Mem) -> SetupAgentLinkInstalled {
  var s = SetupAgentLinkInstalled.Sources()
  s.status = { {
    fake.calls.append("status")
    // Po cofnięciu plik zmieniony przez osobę zostaje ze znacznikiem, więc `status` mówi o nim `outdated`.
    let st = fake.installed ? "installed" : "missing"
    let cmd = !fake.installed && fake.commandEdited ? "outdated" : st, note = !fake.installed && fake.noteEdited ? "outdated" : st
    return .success(AgentLinkState(result: fake.installed ? .ok : .notInstalled, command: cmd, note: note,
                                   commandPath: "/x/.local/bin/modularos", notePath: "/x/.claude/skills/modularos/SKILL.md"))
  } }
  s.uninstall = { {
    fake.calls.append("uninstall")
    fake.gestureAtUninstall = AgentSwitch(storage: flags).installedByGesture
    fake.installed = false
    let cmd = "/x/.local/bin/modularos", note = "/x/.claude/skills/modularos/SKILL.md"
    var warnings: [DaemonWarning] = []
    // Starsza usługa: ostrzeżenie bez pola `path` (strona rozpoznaje plik po komunikacie).
    if fake.commandEdited { warnings.append(DaemonWarning(code: "edited", message: "changed by hand", path: cmd)) }
    if fake.noteEdited {
      warnings.append(DaemonWarning(code: "edited", message: "\(note) was changed by hand after modularOS added it, so it stays.",
                                    path: fake.commandEdited ? note : nil))
    }
    return .success(HooksDocument(command: .uninstall, dryRun: false,
                                  result: fake.commandEdited && fake.noteEdited ? .nothingToRemove : .uninstalled, exitCode: 0,
                                  files: [HooksFile(target: "command", path: cmd, status: fake.commandEdited ? .absent : .delete),
                                          HooksFile(target: "note", path: note, status: fake.noteEdited ? .absent : .delete)],
                                  summary: "", warnings: warnings))
  } }
  s.background = { $0() }
  s.main = { $0() }
  s.reveal = { fake.revealed.append($0.map(\.path)) }
  return SetupAgentLinkInstalled(storage: flags, sources: s)
}

@Suite struct SetupInstalledAgentLinkTests {
  @Test func jedenWierszIUndoZdejmujeZnacznikIPliki() throws {
    let fake = Fake(), flags = Mem()
    AgentSwitch(storage: flags).installedByGesture = true
    let a = make(fake, flags)
    a.load()
    var p = page(a)
    #expect(p.rows.map(\.title) == [AgentCopy.installedRow])
    #expect(p.rows.first?.lines.map(\.text) == ["/x/.local/bin/modularos", "/x/.claude/skills/modularos/SKILL.md"])
    #expect(p.rows.flatMap(\.buttons).filter { $0.label == SetupCopy.Classic.undo }.count == 1, "jedno Undo… na oba pliki")
    let undo = try #require(p.rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
    #expect(a.handle(undo.action))
    p = page(a)
    let sheet = try #require(p.confirm)
    #expect(sheet.what == "The modularos command and the note for Claude")
    #expect(fake.calls == ["status"], "arkusz niczego nie uruchamia")
    let confirm = try #require(sheet.buttons.first { $0.action == .confirmUndo })
    #expect(a.handle(confirm.action))
    #expect(fake.calls == ["status", "uninstall", "status"])
    #expect(fake.gestureAtUninstall == false, "znacznik zdjęty przed usunięciem plików")
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    p = page(a)
    #expect(p.rows.isEmpty && p.confirm == nil)
    #expect(p.notes.contains { $0.text == AgentCopy.installedUndoDone })
    #expect(!p.notes.contains { $0.text == SetupCopy.nothingInstalled }, "bez „…yet” zaraz po usunięciu")
  }

  @Test func undoMowiPrawdeOPlikuZmienionymPrzezOsobe() throws {
    let fake = Fake(), flags = Mem()
    fake.noteEdited = true
    AgentSwitch(storage: flags).installedByGesture = true
    let a = make(fake, flags)
    a.load()
    let undo = try #require(page(a).rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
    _ = a.handle(undo.action)
    let confirm = try #require(page(a).confirm?.buttons.first { $0.action == .confirmUndo })
    #expect(a.handle(confirm.action))
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    let notes = page(a).notes.map(\.text)
    #expect(notes.contains("Removed what modularOS added. A file you changed stays: /x/.claude/skills/modularos/SKILL.md."))
    #expect(!notes.contains(AgentCopy.installedUndoDone), "bez „Removed.”, gdy plik został")
    #expect(!notes.contains(SetupCopy.nothingInstalled), "bez „…yet” zaraz po cofnięciu")
  }

  @Test func undoBezUsunieciaNieMowiRemoved() throws {
    let fake = Fake(), flags = Mem()
    fake.noteEdited = true
    fake.commandEdited = true
    AgentSwitch(storage: flags).installedByGesture = true
    let a = make(fake, flags)
    a.load()
    let undo = try #require(page(a).rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
    _ = a.handle(undo.action)
    let confirm = try #require(page(a).confirm?.buttons.first { $0.action == .confirmUndo })
    #expect(a.handle(confirm.action))
    #expect(!AgentSwitch(storage: flags).installedByGesture)
    let notes = page(a).notes.map(\.text)
    #expect(notes.contains("Nothing was removed. Files you changed stay: /x/.local/bin/modularos and /x/.claude/skills/modularos/SKILL.md."))
    #expect(!notes.contains { $0.hasPrefix("Removed") })
    #expect(!notes.contains(SetupCopy.nothingInstalled))
  }

  /// Po cofnięciu plik zmieniony przez osobę zostaje: jego wiersz nie ma „Undo…” (ponowne cofnięcie by go nie usunęło)
  /// ani „From an older modularOS”, mówi, co zrobić, i ma „Show in Finder”, które niczego nie uruchamia poza Finderem.
  @Test func zostawionyPlikBezUndoZShowInFinder() throws {
    for both in [false, true] {
      let fake = Fake(), flags = Mem()
      fake.noteEdited = true
      fake.commandEdited = both
      AgentSwitch(storage: flags).installedByGesture = true
      let a = make(fake, flags)
      a.load()
      let undo = try #require(page(a).rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
      _ = a.handle(undo.action)
      let confirm = try #require(page(a).confirm?.buttons.first { $0.action == .confirmUndo })
      #expect(a.handle(confirm.action))
      let p = page(a)
      #expect(p.rows.count == 1, "\(p.rows)")
      let r = try #require(p.rows.first)
      #expect(r.when.isEmpty && r.when != AgentCopy.installedOlder)
      #expect(!p.allButtons.contains { $0.label == SetupCopy.Classic.undo }, "Undo…, które nic nie usunie")
      let lines = r.lines.map(\.text)
      if both {
        #expect(lines == ["/x/.local/bin/modularos", "/x/.claude/skills/modularos/SKILL.md",
                          "You changed these files, so modularOS left them. Delete them by hand if you do not need them."])
      } else {
        #expect(lines == ["/x/.claude/skills/modularos/SKILL.md",
                          "You changed this file, so modularOS left it. Delete it by hand if you do not need it."])
      }
      let show = try #require(r.buttons.first { $0.label == "Show in Finder" })
      #expect(r.buttons.count == 1)
      #expect(a.handle(show.action))
      #expect(fake.revealed == [both ? ["/x/.claude/skills/modularos/SKILL.md", "/x/.local/bin/modularos"]
                                     : ["/x/.claude/skills/modularos/SKILL.md"]])
      #expect(fake.calls == ["status", "uninstall", "status"], "„Show in Finder” niczego nie cofa")
      #expect(page(a).confirm == nil)
    }
  }

  /// Bez cofnięcia w tym oknie plik ze starszej wersji ma zwykły wiersz z „Undo…” i etykietą.
  @Test func plikZeStarszejWersjiBezCofnieciaMaUndo() throws {
    let fake = Fake(), flags = Mem()
    fake.installed = false
    fake.noteEdited = true
    let a = make(fake, flags)
    a.load()
    let r = try #require(page(a).rows.first)
    #expect(r.when == AgentCopy.installedOlder && r.buttons.map(\.label) == [SetupCopy.Classic.undo])
  }

  @Test func cancelNiczegoNieZmienia() throws {
    let fake = Fake(), flags = Mem()
    AgentSwitch(storage: flags).installedByGesture = true
    let a = make(fake, flags)
    a.load()
    let undo = try #require(page(a).rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
    _ = a.handle(undo.action)
    let cancel = try #require(page(a).confirm?.buttons.first { $0.action == .cancelUndo })
    #expect(a.handle(cancel.action))
    #expect(fake.calls == ["status"])
    #expect(AgentSwitch(storage: flags).installedByGesture)
    #expect(page(a).confirm == nil && page(a).rows.count == 1)
    // Akcje innych wierszy zostają dla rejestru instalatora.
    #expect(!a.handle(.undo("vault|x")))
    #expect(!a.handle(.confirmUndo))
  }
}
