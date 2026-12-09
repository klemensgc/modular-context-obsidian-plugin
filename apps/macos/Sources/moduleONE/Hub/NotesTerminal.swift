// Learn w Terminalu: wykonanie „Open in Terminal” / „Copy command” (okno Set Up i Agent Gallery). Logika (polecenie,
// plik .command, instalacja skilla w katalogu notatek) jest w MOCore `NotesSkill`; tu tylko paczka aplikacji, schowek
// i Terminal — oba za wstrzykiwanymi funkcjami, żeby testy i uprząż nie otwierały okien.
import AppKit
import MOCore

enum NotesTerminal {
  /// Źródło skilla w paczce: `Contents/Resources/Skills/modularos-notes` (przy uruchomieniu z `.build/` — z repo).
  static var skillSource: () -> String? = {
    let fm = FileManager.default
    if let r = Bundle.main.resourcePath {
      let p = (r as NSString).appendingPathComponent("Skills/\(NotesSkill.name)")
      if fm.fileExists(atPath: p + "/SKILL.md") { return p }
    }
    if let d = ProcessInfo.processInfo.environment["MO_NOTES_SKILL_DIR"], fm.fileExists(atPath: d + "/SKILL.md") { return d }
    return nil
  }
  /// Node z paczki (`Contents/Helpers/node`) dla pomocnika skilla.
  static var node: () -> String? = {
    let p = (Bundle.main.bundlePath as NSString).appendingPathComponent("Contents/Helpers/node")
    return FileManager.default.isExecutableFile(atPath: p) ? p : nil
  }
  static var openInTerminal: (String) -> Bool = { file in
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", "Terminal", file]
    do { try p.run() } catch { return false }
    return true
  }
  static var copy: (String) -> Void = { text in
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// Instaluje (albo odświeża) skill w katalogu notatek i otwiera go w Terminalu albo kopiuje polecenie.
  static func run(_ a: NotesAction, _ paths: NotesPaths) -> NotesOutcome {
    guard let src = skillSource() else { log("notes.terminal no-source"); return .failed }
    do {
      let r = try NotesSkill.install(source: src, paths: paths, node: node())
      switch a {
      case .open:
        log("notes.terminal open")
        return openInTerminal(r.commandFile) ? .opened : .failed
      case .copy:
        copy(r.command)
        log("notes.terminal copy")
        return .copied
      }
    } catch {
      log("notes.terminal install-failed")
      return .failed
    }
  }
}
