// Learn w Terminalu: notatki powstają razem z właścicielem w jego sesji Claude Code (skill „modularos-notes”),
// nie automatem w onboardingu. Tu czysta logika: polecenie do schowka, treść pliku .command, instalacja skilla
// do <vault>/.claude/skills/modularos-notes/ (tylko tam, nigdy do ~/.claude) i paths.json (0600) obok. Wyjątek spoza
// tego pliku: notka `~/.claude/skills/modularos/SKILL.md` zakładana przez Connect (`dockd agent-link`), widoczna
// w podglądzie przed zapisem i zdejmowana przez Undo.
// Aktualizacja skilla nadpisuje wyłącznie pliki skilla; notatek w vaulcie nie dotyka.
import Foundation

public struct NotesPaths: Equatable, Sendable {
  public var vault: String
  public var prompts: String
  public init(vault: String, prompts: String) { self.vault = vault; self.prompts = prompts }
}

public struct NotesInstall: Equatable, Sendable {
  public var command: String
  public var commandFile: String
  public var skillDir: String
}

public enum NotesSkillError: Error, Equatable { case noSource, badPaths, io(String) }

public enum NotesSkill {
  public static let name = "modularos-notes"
  /// Polecenie startowe dla Claude Code: skill z `.claude/skills/` katalogu notatek wywołany po nazwie.
  public static let slash = "/modularos-notes"

  public static func skillDir(vault: String) -> String { (vault as NSString).appendingPathComponent(".claude/skills/\(name)") }
  public static func commandFile(vault: String) -> String { (vault as NSString).appendingPathComponent(".claude/\(name).command") }

  /// Cytat do powłoki w apostrofach (`'` → `'\''`).
  public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

  /// To, co trafia do schowka po „Copy command”.
  public static func command(vault: String) -> String { "cd \(shellQuote(vault)) && claude \(shellQuote(slash))" }

  /// Plik otwierany w Terminalu po „Open in Terminal”: katalog notatek, potem Claude Code w powłoce logowania
  /// użytkownika (tam jest jego PATH z `claude`).
  public static func commandFileText(vault: String) -> String {
    """
    #!/bin/bash
    # modularOS: write your notes together with Claude Code (skill \(name)).
    # Runs in your own Claude Code session, on your plan, with the model you pick there.
    cd \(shellQuote(vault)) || { echo "The notes folder is missing. Open Learn how you work in modularOS again."; exit 1; }
    exec "${SHELL:-/bin/zsh}" -lic \(shellQuote("claude " + shellQuote(slash)))

    """
  }

  public static func pathsJSON(_ p: NotesPaths, node: String?) -> String {
    func j(_ s: String) -> String {
      let d = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data()
      let a = String(data: d, encoding: .utf8) ?? "[\"\"]"
      return String(a.dropFirst().dropLast())
    }
    var lines = ["  \"v\": 1", "  \"vault\": \(j(p.vault))", "  \"prompts\": \(j(p.prompts))"]
    if let node, node.hasPrefix("/") { lines.append("  \"node\": \(j(node))") }
    return "{\n" + lines.joined(separator: ",\n") + "\n}\n"
  }

  /// Uprawnienie projektu dla pomocnika (tylko gdy w katalogu notatek nie ma jeszcze `.claude/settings.json`).
  public static let settingsJSON = """
  {
    "permissions": {
      "allow": [
        "Bash(.claude/skills/modularos-notes/scripts/notes:*)"
      ]
    }
  }

  """

  /// Kopiuje skill z paczki aplikacji do katalogu notatek, zapisuje paths.json (0600) i plik .command (0700).
  /// Pliki spoza skilla (notatki, START.md, _schema.md, własne ustawienia) zostają nietknięte.
  ///
  /// `skillRoot`: katalog, w którego `.claude/skills/` trafia skill, gdy ma żyć poza katalogiem notatek (folder
  /// przewodnika). Wtedy powstają wyłącznie pliki skilla i paths.json (ze ścieżkami do prawdziwego zbioru i katalogu
  /// notatek); katalog notatek, plik .command i `.claude/settings.json` nie są tworzone ani zmieniane (ustawienia
  /// folderu należą do wołającego), a `command` i `commandFile` wyniku są puste. nil = zachowanie Learn.
  @discardableResult
  public static func install(source: String, paths: NotesPaths, node: String?, skillRoot: String? = nil,
                             fm: FileManager = .default) throws -> NotesInstall {
    guard paths.vault.hasPrefix("/"), paths.prompts.hasPrefix("/"), !paths.vault.contains("\0") else { throw NotesSkillError.badPaths }
    if let r = skillRoot { guard r.hasPrefix("/"), !r.contains("\0") else { throw NotesSkillError.badPaths } }
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: (source as NSString).appendingPathComponent("SKILL.md")),
          fm.fileExists(atPath: source, isDirectory: &isDir), isDir.boolValue else { throw NotesSkillError.noSource }
    let root = skillRoot ?? paths.vault
    let dir = skillDir(vault: root)
    do {
      for d in [root, (root as NSString).appendingPathComponent(".claude"),
                (root as NSString).appendingPathComponent(".claude/skills"), dir] {
        try makeRealDir(d, fm: fm)
      }
      try copyFiles(from: source, to: dir, fm: fm)
      try writeAtomic(Data(pathsJSON(paths, node: node).utf8), to: (dir as NSString).appendingPathComponent("paths.json"), mode: 0o600, fm: fm)
      if skillRoot != nil { return NotesInstall(command: "", commandFile: "", skillDir: dir) }
      let cmd = commandFile(vault: paths.vault)
      try writeAtomic(Data(commandFileText(vault: paths.vault).utf8), to: cmd, mode: 0o700, fm: fm)
      let settings = (paths.vault as NSString).appendingPathComponent(".claude/settings.json")
      if !fm.fileExists(atPath: settings) { try writeAtomic(Data(settingsJSON.utf8), to: settings, mode: 0o600, fm: fm) }
      return NotesInstall(command: command(vault: paths.vault), commandFile: cmd, skillDir: dir)
    } catch let e as NotesSkillError { throw e } catch { throw NotesSkillError.io(String(describing: type(of: error))) }
  }

  /// Kopia plików skilla z paczki do `dir` (katalogi 0700, pliki 0600, wykonywalne 0700); dowiązanie w miejscu
  /// katalogu albo pliku docelowego = odmowa. Wspólna z instalacją skilla przewodnika.
  static func copyFiles(from source: String, to dir: String, fm: FileManager) throws {
    guard let walker = fm.enumerator(atPath: source) else { throw NotesSkillError.noSource }
    var files: [String] = []
    while let rel = walker.nextObject() as? String {
      let src = (source as NSString).appendingPathComponent(rel)
      let attrs = try fm.attributesOfItem(atPath: src)
      let type = attrs[.type] as? FileAttributeType
      if type == .typeDirectory { try makeRealDir((dir as NSString).appendingPathComponent(rel), fm: fm) }
      else if type == .typeRegular { files.append(rel) }
    }
    for rel in files.sorted() {
      let src = (source as NSString).appendingPathComponent(rel), dst = (dir as NSString).appendingPathComponent(rel)
      let data = try Data(contentsOf: URL(fileURLWithPath: src))
      let mode = ((try fm.attributesOfItem(atPath: src))[.posixPermissions] as? NSNumber)?.int16Value ?? 0o644
      try writeAtomic(data, to: dst, mode: (mode & 0o100) != 0 ? 0o700 : 0o600, fm: fm)
    }
  }

  static func makeRealDir(_ d: String, fm: FileManager) throws {
    if let t = (try? fm.attributesOfItem(atPath: d))?[.type] as? FileAttributeType {
      if t != .typeDirectory { throw NotesSkillError.badPaths }   // dowiązanie albo plik w miejscu katalogu
      return
    }
    try fm.createDirectory(atPath: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  static func writeAtomic(_ data: Data, to path: String, mode: Int16, fm: FileManager) throws {
    if let t = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType, t == .typeSymbolicLink { throw NotesSkillError.badPaths }
    let tmp = path + ".\(UUID().uuidString.prefix(8)).tmp"
    guard fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: mode]) else { throw NotesSkillError.io("create") }
    try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp)
    if rename(tmp, path) != 0 { try? fm.removeItem(atPath: tmp); throw NotesSkillError.io("rename") }
  }
}
