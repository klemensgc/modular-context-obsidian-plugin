// Przewodnik jako pierwszy agent: pole „+” przewodnika i to, co dzieje się dopiero po kliknięciu „Start” w tym polu.
//   · `field(for:)` — sam odczyt (czy folder `~/modularOS-guide` istnieje, czy ma cudze ustawienia Claude Code); nic nie
//     zakłada i nie zapisuje. Cudze ustawienia = zdanie pod polem bez względu na zgodę: „Start” w takim folderze
//     niczego nie zakłada i nie uruchamia (sprawdzane jeszcze raz w chwili „Start”),
//   · `run` — po „Start”: folder, skill przewodnika (`AgentGuideSkill.install` z regułami odczytów polecenia
//     `modularos` dla katalogu domowego prośby; wariant ze skillem notatek tylko wtedy,
//     gdy człowiek zgodził się na odczyt dawnych promptów i odczyt się powiódł) i `POST /api/projects/add {cwd}`.
//     Reguły folderu dostają hook strażnika na port usługi (`hookPort`, z lokalnego połączenia z usługą). O trybie
//     uprawnień sesji (`--permission-mode auto` albo tryb zwykły) rozstrzyga usługa przy `POST /api/spawn`: wersja
//     Claude Code, którą zna, ten folder i hook strażnika w jego regułach. Aplikacja nie wysyła trybu.
//     Wynik to folder z listy projektów albo prawdziwe zdanie o porażce. Ponowienie jest bezpieczne: instalacja jest
//     idempotentna, a trasa projektów zwraca ten sam wpis dla tego samego folderu.
// Agenta uruchamia dopiero `.spawn` z automatu pola (`WidgetPlus.guideReady`), drogą bezpośrednią, z nazwą „Guide”.
// Log tylko klasami, bez ścieżek.
import AppKit
import MOCore

/// Prośba o otwarcie pola przewodnika: katalog domowy, ścieżki notatek (tylko po zgodzie i udanym odczycie) i tekst
/// pola (nil = `AgentGuideSkill.prompt`). Tekst prośby stoi w polu jak prompt przewodnika: Enter przy nim nic nie robi,
/// agent rusza dopiero po „Start”.
struct GuideLaunchRequest: Equatable {
  var home: String
  var notes: NotesPaths?
  var prompt: String? = nil
}

enum GuideLaunch {
  /// Źródło skilla w paczce: `Contents/Resources/Skills/modularos-guide` z jednym plikiem `SKILL.md` (przy uruchomieniu
  /// z `.build/` — ze zmiennej).
  static var skillSource: () -> String? = {
    let fm = FileManager.default
    if let r = Bundle.main.resourcePath {
      let p = (r as NSString).appendingPathComponent("Skills/\(AgentGuideSkill.name)")
      if fm.fileExists(atPath: p + "/SKILL.md") { return p }
    }
    if let d = ProcessInfo.processInfo.environment["MO_GUIDE_SKILL_DIR"], fm.fileExists(atPath: d + "/SKILL.md") { return d }
    return nil
  }

  /// Port usługi dla hooka strażnika w regułach folderu (lokalne połączenie z usługą); nil = inny transport (bez
  /// hooka, a usługa nie da wtedy trybu auto). Testy podmieniają.
  static var hookPort: (DaemonPoster) -> Int? = { poster in (poster as? LocalDaemonPoster)?.port }

  /// Pole przewodnika dla prośby: napis folderu i zdania pod polem (sam odczyt dysku).
  static func field(for r: GuideLaunchRequest, fm: FileManager = .default) -> WidgetPlusGuide {
    let folder = AgentGuideSkill.folder(home: r.home)
    var dir: ObjCBool = false
    let exists = fm.fileExists(atPath: folder, isDirectory: &dir) && dir.boolValue
    let foreign = exists && AgentGuideSkill.foreignSettings(folder: folder, home: r.home, fm: fm)
    return WidgetPlusGuide(prompt: r.prompt ?? AgentGuideSkill.prompt,
                           folderLabel: exists ? AgentGuideCopy.folderExisting : AgentGuideCopy.folderNew,
                           note: exists ? AgentGuideCopy.noteExisting : AgentGuideCopy.noteNew,
                           warning: foreign ? AgentGuideCopy.foreignSettings : nil)
  }

  /// Folder i skill w folderze przewodnika (synchronicznie). Błąd = zdanie do pokazania pod polem.
  static func install(_ r: GuideLaunchRequest, hookPort: Int? = nil,
                      fm: FileManager = .default) -> Result<AgentGuideInstall, WidgetPlusGuideFailure> {
    guard let src = skillSource() else { log("guide.launch no-source"); return .failure(.init(AgentGuideCopy.noSkill)) }
    var notes: AgentGuideNotes?
    if let p = r.notes, let ns = NotesTerminal.skillSource() {
      notes = AgentGuideNotes(source: ns, paths: p, node: NotesTerminal.node())
    }
    do {
      let i = try AgentGuideSkill.install(source: src, folder: AgentGuideSkill.folder(home: r.home), notes: notes,
                                            home: r.home, hookPort: hookPort, fm: fm)
      log("guide.launch installed notes=\(i.notesSkillDir == nil ? 0 : 1) guard=\(hookPort == nil ? 0 : 1)")
      return .success(i)
    } catch AgentGuideError.foreignSettings {
      log("guide.launch foreign-settings")
      return .failure(.init(AgentGuideCopy.foreignSettings))
    } catch NotesSkillError.badPaths {
      log("guide.launch bad-folder")
      return .failure(.init(AgentGuideCopy.badFolder))
    } catch NotesSkillError.noSource {
      log("guide.launch no-source")
      return .failure(.init(AgentGuideCopy.noSkill))
    } catch {
      log("guide.launch install-failed")
      return .failure(.init(AgentGuideCopy.installFailed))
    }
  }

  /// Po „Start”: instalacja, potem `POST /api/projects/add`. `done` z wynikiem (wątek dowolny; sterownik oddaje go
  /// na wątek główny).
  static func run(_ r: GuideLaunchRequest, poster: DaemonPoster,
                  done: @escaping @Sendable (Result<WidgetPlusFolder, WidgetPlusGuideFailure>) -> Void) {
    let installed: AgentGuideInstall
    switch install(r, hookPort: hookPort(poster)) {
    case let .success(i): installed = i
    case let .failure(e): return done(.failure(e))
    }
    let folder = installed.folder
    guard let body = try? VaultBuilderPlan.projectsAddBody(vault: folder) else { return done(.failure(.init(AgentGuideCopy.addFailed))) }
    poster.postJSON(path: "/api/projects/add", body: body, timeoutMs: 10_000) { res in
      guard let f = PlusAgentDriver.addedFolder(res, path: folder) else {
        log("guide.launch add-failed")
        return done(.failure(.init(AgentGuideCopy.addFailed)))
      }
      log("guide.launch added")
      done(.success(WidgetPlusFolder(id: f.id, label: AgentGuideSkill.folderName)))
    }
  }
}
