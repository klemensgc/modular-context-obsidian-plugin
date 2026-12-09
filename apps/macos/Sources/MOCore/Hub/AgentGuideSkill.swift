// Przewodnik jako pierwszy agent: czysta logika folderu przewodnika (bez interfejsu i bez wywołań z widoków).
// Folder `~/modularOS-guide` dostaje skill „modularos-guide” (jeden plik `SKILL.md`: wiedzę o aplikacji daje polecenie
// `modularos guide`) w `.claude/skills/`, `CLAUDE.md` z jednym zdaniem kierującym do skilla i `.claude/settings.json`
// z regułami uprawnień Claude Code.
//
// Reguły folderu (Claude Code: deny wygrywa z ask i allow na każdym poziomie ustawień, także w trybie bypass;
// `defaultMode` projektu wygrywa z ustawieniem użytkownika):
//   · w obu wariantach deny dla Edit, Write, NotebookEdit, WebFetch, WebSearch, wszystkich narzędzi MCP (`mcp__*`,
//     także konektorów konta Claude), subagentów (Task, Agent), Workflow, CronCreate, RemoteTrigger, PublishPlugin
//     i ShareOnboardingGuide, Read dla ~/.claude, ~/.codex, ~/.modular-context oraz rodzin poleceń Bash sieciowych,
//     niszczących i sterujących Makiem (`denyBash`, np. curl, ssh, rm, sudo, osascript, defaults, open), których
//     przewodnik nigdy nie potrzebuje. Całe Bash nie jest w deny: allow to
//     same odczyty polecenia `modularos` (`guide`, `status`, `list`, `get`, `log`) po nazwie i po pełnej ścieżce
//     `<dom>/.local/bin/modularos` (reguła po nazwie nie pasuje do pełnej ścieżki). Zmiany (`set`, `do`, `show`) nie
//     mają allow: idą przez kartę Allow programu agenta, a operacje otwierające Maca dodatkowo przez pytanie aplikacji.
//     Każde inne polecenie Bash w tym folderze odrzuca strażnik usługi (`guide-bash-guard.ts`);
//   · ze zgodą (wyrażoną wcześniej w aplikacji, strzeżoną drogą Learn): do folderu trafia też skill notatek
//     („modularos-notes”, ta sama instalacja co Learn, `NotesSkill.install` z `skillRoot`), a allow dostaje dodatkowo
//     pomocnika notatek;
//   · w obu wariantach `blockReadsOutsideWorkingDirectories: true`: Claude Code twardo blokuje odczyt poza folderem
//     przewodnika, także narzędziem Read i poleceniami Bash w rodzaju cat czy head. Reguły allow folderu Claude Code
//     stosuje dopiero po zaakceptowaniu ekranu zaufania do folderu, więc odczyt może najpierw poprosić o zgodę kartą.
// Tryb uprawnień: plik reguł ma zawsze `"defaultMode": "default"` (Claude Code nie bierze trybu auto z ustawień
// projektu). Tryb auto sesja przewodnika dostaje flagą `--permission-mode auto` w poleceniu startu, które składa usługa
// (`guideSpawnMode` w core/packages/daemon/src/core/spawn.ts: tylko Claude Code od `autoModeMinClaude`, tylko ten
// folder, tylko z hookiem strażnika niżej). Nigdy `bypassPermissions` ani `dontAsk`. Plik z `auto` zapisany przez
// wcześniejszą wersję jest rozpoznawany jako plik przewodnika i przy następnym „Start” wraca do `default`.
// Hook strażnika (`hookPort` znany): PreToolUse z matcherem `Bash|Monitor` (oba narzędzia uruchamiające powłokę), wpis http na `/hook/decide` usługi. Ten sam predykat
// co przy prośbie o zgodę (`guide-bash-guard.ts`) odrzuca wtedy każde polecenie inne niż proste `modularos` w każdym
// trybie uprawnień, także gdy w trybie auto polecenie nie przechodzi przez prośbę o zgodę. Hook jest tylko w tym folderze.
// Folder z cudzym `.claude/settings.json` (bez naszych reguł): odmowa (`AgentGuideError.foreignSettings`), zanim
// cokolwiek zostanie zapisane — przewodnik nie rusza bez swoich zakazów.
// Istniejące pliki folderu zostają nietknięte; wyjątek: `.claude/settings.json` bajt w bajt równy jednej z wersji
// pisanych tutaj, bieżących albo dawnych (to plik przewodnika, nie człowieka), przechodzi na bieżącą wersję zgodną
// ze zgodą. Dowiązania symboliczne w miejscu folderu, katalogów i plików przewodnika = odmowa, zanim cokolwiek
// zostanie zapisane. Wyjątek od „nic poza skillem”: plik „What your superagent knows” (`superagent.md`, `SuperagentFile`)
// powstaje z szablonu, gdy go nie ma (także jako dowiązanie: wtedy nic), i nigdy nie jest nadpisywany. Plik, który skill przewodnika miał dawniej, a którego źródło już nie ma (`retiredFiles`, dziś
// `knowledge.md` z dawną wiedzą), znika z katalogu skilla przy instalacji; nic poza katalogiem skilla nie jest usuwane.
import Foundation

/// Skill notatek do zainstalowania w folderze przewodnika (tylko po zgodzie na czytanie dawnych promptów).
public struct AgentGuideNotes: Equatable, Sendable {
  public var source: String
  public var paths: NotesPaths
  public var node: String?
  public init(source: String, paths: NotesPaths, node: String?) { self.source = source; self.paths = paths; self.node = node }
}

/// Folder przewodnika ma cudze `.claude/settings.json`: przewodnik nie rusza i niczego tam nie zapisuje.
public enum AgentGuideError: Error, Equatable { case foreignSettings }

public struct AgentGuideInstall: Equatable, Sendable {
  public var folder: String
  public var skillDir: String
  /// Katalog skilla notatek w folderze przewodnika; nil = bez zgody (skill notatek nie był instalowany).
  public var notesSkillDir: String?
  /// Pierwszy prompt agenta (jedna linia, przechodzi `CommanderClient.spawnPrompt`).
  public var prompt: String
  public var name: String
}

public enum AgentGuideSkill {
  public static let name = "modularos-guide"
  /// Nazwa agenta przewodnika przy wcięciu.
  public static let agentName = "Guide"
  public static let folderName = "modularOS-guide"
  /// Pierwszy prompt: wywołanie skilla po nazwie na początku wiadomości uruchamia go wprost (opis skilla sam w sobie
  /// nie gwarantuje wczytania), reszta zdania jest dla człowieka i trafia do skilla jako argument.
  public static let prompt = "/modularos-guide Hi! Help me set up modularOS."

  public static let claudeMD = """
  This folder belongs to the modularOS guide: in every session here, use the modularos-guide skill and follow it.

  """

  /// Zakazy dawnych wersji pliku reguł (bez narzędzi MCP, subagentów i harmonogramów).
  static let denyBefore = ["Edit", "Write", "NotebookEdit", "WebFetch", "WebSearch",
                           "Read(~/.claude/**)", "Read(~/.codex/**)", "Read(~/.modular-context/**)"]
  /// Narzędzia, którymi sesja mogłaby coś zmienić albo wysłać poza Maca: wszystkie MCP (`mcp__*`, w tym konektory
  /// konta Claude), subagenci, Workflow, harmonogramy i zdalne wyzwalacze, publikacje. Nieznana nazwa w deny nie szkodzi.
  static let denyTools = ["mcp__*", "Task", "Agent", "Workflow", "CronCreate", "RemoteTrigger", "PublishPlugin",
                          "ShareOnboardingGuide"]
  /// Zakazy wersji z odczytami polecenia, sprzed zakazu rodzin Bash (rozpoznawane jako dawne).
  static let denyAlways = denyBefore + denyTools
  /// Rodziny poleceń Bash, które nie mają nic wspólnego z odczytami `modularos` ani pomocnikiem notatek: sieć, zdalne
  /// powłoki, usuwanie i przenoszenie plików, uprawnienia, podnoszenie uprawnień, sterowanie Makiem i aplikacjami.
  /// Deny wygrywa z allow i z kartą, więc działa także w sesji bez hooków strażnika.
  static let denyBash = ["curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "telnet", "ftp", "rm", "rmdir",
                         "mv", "dd", "sudo", "su", "chmod", "chown", "osascript", "defaults", "open", "launchctl",
                         "security", "kill", "pkill", "killall", "tailscale"].map { "Bash(\($0):*)" }
  /// Zakazy bieżącej wersji pliku reguł.
  static let denyNow = denyAlways + denyBash
  /// Pliki, które skill przewodnika miał w dawnych wersjach; przy instalacji znikają z katalogu skilla, jeśli źródło
  /// ich nie ma (dawna wiedza przeczyłaby `modularos guide`).
  static let retiredFiles = ["knowledge.md"]
  /// Allow dla pomocnika skilla notatek (ten sam wzorzec co w katalogu notatek Learn), tylko ze zgodą.
  public static let notesHelperRule = "Bash(.claude/skills/\(NotesSkill.name)/scripts/notes:*)"
  /// Matcher hooka strażnika: narzędzia uruchamiające powłokę (Monitor uruchamia polecenie jak Bash). Ten sam napis
  /// sprawdza usługa (`GUIDE_HOOK_MATCHER` w spawn.ts), zanim da sesji tryb auto.
  public static let hookMatcher = "Bash|Monitor"
  /// Odczyty polecenia `modularos`, które przewodnik uruchamia bez karty. Zmian (`set`, `do`, `show`) tu nie ma.
  public static let readCommands = ["guide", "status", "list:*", "get:*", "log"]
  /// Polecenie `modularos` w katalogu domowym (tam kładzie je Connect).
  public static func commandPath(home: String) -> String {
    (home as NSString).appendingPathComponent(".local/bin/modularos")
  }

  /// Reguły allow odczytów: po nazwie i po pełnej ścieżce. Ścieżka z innymi znakami niż litery, cyfry, `/`, `.`, `_`,
  /// `-` (spacja, nawias, cudzysłów) nie dostaje reguły po ścieżce: wywołanie po ścieżce pyta wtedy kartą.
  public static func readRules(home: String) -> [String] {
    let byName = readCommands.map { "Bash(modularos \($0))" }
    let path = commandPath(home: home)
    let safe = path.hasPrefix("/") && path.unicodeScalars.allSatisfy {
      ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "/._-".unicodeScalars.contains($0)
    }
    return safe ? byName + readCommands.map { "Bash(\(path) \($0))" } : byName
  }

  public static func folder(home: String) -> String { (home as NSString).appendingPathComponent(folderName) }
  public static func skillDir(folder: String) -> String { (folder as NSString).appendingPathComponent(".claude/skills/\(name)") }

  /// Najstarsza wersja Claude Code, w której przewodnik startuje w trybie auto (tryb `auto` jest w tej wersji, także
  /// jako tryb domyślny konta). Starsza albo nieznana wersja = tryb zwykły. Tę samą wartość ma usługa
  /// (`GUIDE_AUTO_MIN_CLAUDE`, test pilnuje zgodności).
  public static let autoModeMinClaude = "2.1.329"
  /// Tryby uprawnień w plikach reguł przewodnika: bieżący `default` i `auto` z wcześniejszej wersji (tylko rozpoznanie).
  /// Żaden nie pomija uprawnień.
  public static let permissionModes = ["auto", "default"]
  /// Trasa hooka strażnika w usłudze.
  public static func hookURL(port: Int) -> String { "http://127.0.0.1:\(port)/hook/decide" }
  /// Limit hooka strażnika (s): werdykt nie czeka na człowieka.
  static let hookTimeout = 10

  /// Czy Claude Code w tej wersji zna tryb auto (`x.y.z`, porównanie liczbowe; nil albo zła postać = nie).
  public static func autoModeSupported(claudeVersion: String?) -> Bool {
    func parts(_ v: String) -> [Int]? {
      let core = v.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
      let xs = core.split(separator: ".", omittingEmptySubsequences: false).prefix(3).map { Int($0.prefix { $0.isASCII && $0.isNumber }) }
      guard xs.count == 3, xs.allSatisfy({ $0 != nil }) else { return nil }
      return xs.map { $0! }
    }
    guard let v = claudeVersion, let have = parts(v), let min = parts(autoModeMinClaude) else { return false }
    return !have.lexicographicallyPrecedes(min)
  }

  /// `.claude/settings.json` folderu przewodnika. `promptsConsent`: człowiek zgodził się w aplikacji na czytanie
  /// dawnych promptów. `home`: katalog domowy z poleceniem `~/.local/bin/modularos`. `hookPort`: port usługi dla hooka
  /// strażnika (nil = bez hooka; usługa nie da wtedy sesji trybu auto). Tryb zawsze `default`.
  public static func settingsJSON(promptsConsent: Bool, home: String = NSHomeDirectory(), hookPort: Int? = nil) -> String {
    settingsJSON(promptsConsent: promptsConsent, home: home, deny: denyNow, hookPort: hookPort)
  }

  /// Wersja z odczytami polecenia i danym deny (`denyNow` = bieżąca, `denyAlways` = sprzed zakazu rodzin Bash),
  /// trybem z `permissionModes` i opcjonalnym hookiem strażnika.
  static func settingsJSON(promptsConsent: Bool, home: String, deny: [String], mode: String = "default",
                           hookPort: Int? = nil) -> String {
    func list(_ xs: [String]) -> String { xs.map { "      \"\($0)\"" }.joined(separator: ",\n") }
    let allow = readRules(home: home) + (promptsConsent ? [notesHelperRule] : [])
    let safe = permissionModes.contains(mode) ? mode : "default"
    let permissions = "  \"permissions\": {\n    \"defaultMode\": \"\(safe)\",\n"
      + "    \"blockReadsOutsideWorkingDirectories\": true,\n"
      + "    \"allow\": [\n\(list(allow))\n    ],\n"
      + "    \"deny\": [\n\(list(deny))\n    ]\n  }"
    guard let port = hookPort, (1...65535).contains(port) else { return "{\n\(permissions)\n}\n" }
    let hooks = "  \"hooks\": {\n    \"PreToolUse\": [\n      {\n        \"matcher\": \"\(hookMatcher)\",\n        \"hooks\": [\n"
      + "          {\n            \"type\": \"http\",\n            \"url\": \"\(hookURL(port: port))\",\n"
      + "            \"timeout\": \(hookTimeout),\n            \"headers\": {\n              \"X-MC-Dock\": \"1\"\n            }\n"
      + "          }\n        ]\n      }\n    ]\n  }"
    return "{\n\(permissions),\n\(hooks)\n}\n"
  }

  /// Dawne wersje (rozpoznawane jako plik przewodnika i podmieniane): Bash w deny bez zgody, allow tylko dla pomocnika
  /// notatek; `blockReads` false = sprzed blokady odczytu poza folderem, `deny` = `denyBefore` = sprzed zakazu narzędzi
  /// MCP, subagentów i harmonogramów.
  static func legacySettingsJSON(promptsConsent: Bool, blockReads: Bool, deny always: [String]) -> String {
    func list(_ xs: [String]) -> String { xs.map { "      \"\($0)\"" }.joined(separator: ",\n") }
    let deny = promptsConsent ? always : ["Bash"] + always
    var body = "{\n  \"permissions\": {\n    \"defaultMode\": \"default\",\n"
    if blockReads { body += "    \"blockReadsOutsideWorkingDirectories\": true,\n" }
    if promptsConsent { body += "    \"allow\": [\n\(list([notesHelperRule]))\n    ],\n" }
    body += "    \"deny\": [\n\(list(deny))\n    ]\n  }\n}\n"
    return body
  }

  /// Port w adresie hooka strażnika, do którego `foreignSettings` sprowadza plik przed porównaniem (port usługi bywa
  /// inny przy każdej instalacji; plik z innym portem to nadal plik przewodnika).
  static let canonicalHookPort = 1

  /// Wszystkie wersje pliku reguł, które pisał przewodnik (plik bajt w bajt równy jednej z nich nie jest człowieka):
  /// bieżące dwie z hookiem strażnika (port `canonicalHookPort`), dwie bez hooka (też wersja sprzed trybu auto), dwie
  /// z `auto` z wcześniejszej wersji, dwie z odczytami sprzed zakazu rodzin Bash i sześć dawniejszych.
  static func ownSettings(home: String) -> [Data] {
    let hooked = [true, false].map { c in settingsJSON(promptsConsent: c, home: home, deny: denyNow, hookPort: canonicalHookPort) }
    let auto = [true, false].map { c in settingsJSON(promptsConsent: c, home: home, deny: denyNow, mode: "auto") }
    let now = hooked + auto + [true, false].flatMap { c in [denyNow, denyAlways].map { d in settingsJSON(promptsConsent: c, home: home, deny: d) } }
    let last = [true, false].map { c in legacySettingsJSON(promptsConsent: c, blockReads: true, deny: denyAlways) }
    let before = [true, false].flatMap { c in [true, false].map { b in legacySettingsJSON(promptsConsent: c, blockReads: b, deny: denyBefore) } }
    return (now + last + before).map { Data($0.utf8) }
  }

  /// Folder przewodnika ma `.claude/settings.json`, którego nie pisał przewodnik albo którego nie da się przeczytać
  /// (sam odczyt, bez zmian).
  public static func foreignSettings(folder: String, home: String = NSHomeDirectory(), fm: FileManager = .default) -> Bool {
    let settings = (folder as NSString).appendingPathComponent(".claude/settings.json")
    guard fm.fileExists(atPath: settings) else { return false }
    guard let have = fm.contents(atPath: settings) else { return true }
    return !ownSettings(home: home).contains(canonicalPort(have))
  }

  /// Plik z adresem hooka strażnika sprowadzony do `canonicalHookPort` (tylko dokładna postać adresu w cudzysłowie).
  static func canonicalPort(_ data: Data) -> Data {
    guard let text = String(data: data, encoding: .utf8),
          let re = try? NSRegularExpression(pattern: #""http://127\.0\.0\.1:[1-9][0-9]{0,4}/hook/decide""#) else { return data }
    let out = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                          withTemplate: "\"\(hookURL(port: canonicalHookPort))\"")
    return Data(out.utf8)
  }

  /// Zakłada albo odświeża folder przewodnika. `notes` = zgoda na czytanie dawnych promptów (skill notatek ze ścieżkami
  /// do prawdziwego zbioru i katalogu notatek); nil = bez zgody. `home`: katalog domowy polecenia w regułach.
  /// `hookPort`: port usługi dla hooka strażnika (`settingsJSON`).
  @discardableResult
  public static func install(source: String, folder: String, notes: AgentGuideNotes?, home: String = NSHomeDirectory(),
                             hookPort: Int? = nil, fm: FileManager = .default) throws -> AgentGuideInstall {
    let parts = folder.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
    guard folder.hasPrefix("/"), !folder.contains("\0"), !parts.isEmpty,
          !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { throw NotesSkillError.badPaths }
    var isDir: ObjCBool = false
    guard fm.fileExists(atPath: (source as NSString).appendingPathComponent("SKILL.md")),
          fm.fileExists(atPath: source, isDirectory: &isDir), isDir.boolValue else { throw NotesSkillError.noSource }
    if let n = notes {
      var d: ObjCBool = false
      guard fm.fileExists(atPath: (n.source as NSString).appendingPathComponent("SKILL.md")),
            fm.fileExists(atPath: n.source, isDirectory: &d), d.boolValue else { throw NotesSkillError.noSource }
    }
    let claude = (folder as NSString).appendingPathComponent(".claude")
    let skills = (claude as NSString).appendingPathComponent("skills")
    let dir = skillDir(folder: folder)
    let notesDir = NotesSkill.skillDir(vault: folder)
    let claudeFile = (folder as NSString).appendingPathComponent("CLAUDE.md")
    let settings = (claude as NSString).appendingPathComponent("settings.json")
    // Najpierw sprawdzenie, potem zapis: dowiązanie albo zły rodzaj wpisu nie zostawia połowy instalacji.
    for d in [folder, claude, skills, dir, notesDir] { try expect(d, .typeDirectory, fm: fm) }
    let retired = retiredFiles.filter { !fm.fileExists(atPath: (source as NSString).appendingPathComponent($0)) }
      .map { (dir as NSString).appendingPathComponent($0) }
    for f in [claudeFile, settings] + retired { try expect(f, .typeRegular, fm: fm) }
    // Cudze reguły: przewodnik bez swoich zakazów nie rusza, nic nie powstaje (ani katalog, ani skill, ani CLAUDE.md).
    if foreignSettings(folder: folder, home: home, fm: fm) { throw AgentGuideError.foreignSettings }
    do {
      for d in [folder, claude, skills, dir] { try NotesSkill.makeRealDir(d, fm: fm) }
      // Reguły przed skillami: skill nigdy nie leży w folderze bez reguł.
      let want = Data(settingsJSON(promptsConsent: notes != nil, home: home, hookPort: hookPort).utf8)
      if fm.contents(atPath: settings) != want { try NotesSkill.writeAtomic(want, to: settings, mode: 0o600, fm: fm) }
      if !fm.fileExists(atPath: claudeFile) { try NotesSkill.writeAtomic(Data(claudeMD.utf8), to: claudeFile, mode: 0o600, fm: fm) }
      try NotesSkill.copyFiles(from: source, to: dir, fm: fm)
      // Dawny plik skilla (sprawdzony wyżej: zwykły plik albo brak) znika po kopii nowych plików.
      for f in retired where fm.fileExists(atPath: f) { try fm.removeItem(atPath: f) }
      // Szablon pliku superagenta: tylko gdy go nie ma; tekst człowieka zostaje przy każdym „Start” i po aktualizacji.
      _ = try? SuperagentFile.ensure(folder: folder, fm: fm)
      var notesInstalled: String?
      if let n = notes {
        notesInstalled = try NotesSkill.install(source: n.source, paths: n.paths, node: n.node, skillRoot: folder, fm: fm).skillDir
      }
      return AgentGuideInstall(folder: folder, skillDir: dir, notesSkillDir: notesInstalled, prompt: prompt,
                               name: agentName)
    } catch let e as NotesSkillError { throw e } catch { throw NotesSkillError.io(String(describing: type(of: error))) }
  }

  /// Folder przewodnika już stoi (założony przy wcześniejszym „Start”), ma reguły pisane przez przewodnika i nie ma
  /// jeszcze skilla notatek: zgoda kliknięta w Learn w trakcie rozmowy może go teraz dostarczyć. Sam odczyt dysku, bez
  /// podążania za dowiązaniami (dowiązanie w miejscu folderu albo reguł = nie). Nie mówi nic o zgodzie: tę sprawdza
  /// wołający.
  public static func awaitsNotes(folder: String, home: String = NSHomeDirectory(), fm: FileManager = .default) -> Bool {
    func type(_ p: String) -> FileAttributeType? { (try? fm.attributesOfItem(atPath: p))?[.type] as? FileAttributeType }
    let settings = (folder as NSString).appendingPathComponent(".claude/settings.json")
    let notes = (NotesSkill.skillDir(vault: folder) as NSString).appendingPathComponent("SKILL.md")
    guard type(folder) == .typeDirectory, type(settings) == .typeRegular else { return false }
    return !foreignSettings(folder: folder, home: home, fm: fm) && type(notes) == nil
  }

  /// Wpis nieobecny albo istniejący jako dokładnie ten rodzaj (bez podążania za dowiązaniem).
  private static func expect(_ path: String, _ type: FileAttributeType, fm: FileManager) throws {
    guard let t = (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType else { return }
    if t != type { throw NotesSkillError.badPaths }
  }
}

/// Plik „What your superagent knows” (`~/modularOS-guide/superagent.md`): zwykły plik Markdown człowieka, który
/// superagent czyta przy „+” z zaznaczonym „Add context from my other agents” (usługa: `superagent-file.ts`). Szablon
/// z jednym zdaniem instrukcji i pustymi częściami powstaje przy pierwszym „Start” przewodnika albo przy „Open”
/// w Settings › Agents, tylko gdy pliku nie ma; nic tu nigdy go nie nadpisuje. Część między znacznikami `learned`
/// dopisuje pomocnik skilla notatek (`notes.mjs`) po każdej zatwierdzonej notatce; reszta należy do człowieka.
/// Stan (`status`) to sam rodzaj, rozmiar i czas zmiany: treść nie wychodzi z tego typu. Zasady odczytu jak w usłudze:
/// katalog i plik bez dowiązań, plik do `maxBytes`, bez bajtu zerowego, w UTF-8 — inaczej `skipped`.
public enum SuperagentFile {
  public static let fileName = "superagent.md"
  public static let title = "What your superagent knows"
  public static let learnedStart = "<!-- modularos:learned:start -->"
  public static let learnedEnd = "<!-- modularos:learned:end -->"
  /// Zdanie instrukcji szablonu (to samo w `notes.mjs` i w usłudze; samo nie liczy się jako notatka).
  public static let instruction = "Write here what your superagent should know about you and your work. The superagent in + sends this file to the model only when you tick “Add context from my other agents” and click Prepare; your guide in Claude Code reads it only when you ask it to open or edit the file. Never put passwords or keys here."
  /// Szablon bez końcowego znaku nowej linii (plik = `text`). Test usługi porównuje go z szablonem `notes.mjs`.
  static let template = """
  # What your superagent knows

  Write here what your superagent should know about you and your work. The superagent in + sends this file to the model only when you tick “Add context from my other agents” and click Prepare; your guide in Claude Code reads it only when you ask it to open or edit the file. Never put passwords or keys here.

  ## About me

  ## How I work

  ## My projects

  ## Rules for prompts

  ## Learned from your notes

  <!-- modularOS writes the lines between the two markers below after you approve a note; write your own text above them. -->
  <!-- modularos:learned:start -->
  <!-- modularos:learned:end -->
  """
  /// Treść nowego pliku.
  public static var text: String { template + "\n" }
  /// Plik większy niż tyle bajtów jest pomijany (usługa: `FILE_MAX_BYTES`).
  public static let maxBytes = 256 * 1024

  public static func path(folder: String) -> String { (folder as NSString).appendingPathComponent(fileName) }
  public static func path(home: String) -> String { path(folder: AgentGuideSkill.folder(home: home)) }

  public enum State: String, Equatable, Sendable {
    case missing, empty, notes = "has notes", skipped
  }

  public struct Status: Equatable, Sendable {
    public var state: State
    /// Rozmiar w bajtach (0 przy `missing`).
    public var bytes: Int
    public var modified: Date?
    public init(state: State, bytes: Int = 0, modified: Date? = nil) { self.state = state; self.bytes = bytes; self.modified = modified }
  }

  /// Czy po komentarzach HTML zostaje coś poza nagłówkami i zdaniem instrukcji (ta sama reguła co `hasNotes` usługi).
  public static func hasNotes(_ text: String) -> Bool {
    let noComments = text.replacingOccurrences(of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
    return noComments.components(separatedBy: .newlines).contains { line in
      let t = line.trimmingCharacters(in: .whitespaces)
      return !t.isEmpty && t.range(of: "^#{1,6}(\\s|$)", options: .regularExpression) == nil && t != instruction
    }
  }

  /// Stan pliku bez treści. Nigdy nie rzuca.
  public static func status(file: String, fm: FileManager = .default) -> Status {
    let dir = (file as NSString).deletingLastPathComponent
    guard let dt = (try? fm.attributesOfItem(atPath: dir))?[.type] as? FileAttributeType else { return Status(state: .missing) }
    guard dt == .typeDirectory else { return Status(state: .skipped) }
    guard let a = try? fm.attributesOfItem(atPath: file), let t = a[.type] as? FileAttributeType else { return Status(state: .missing) }
    let bytes = (a[.size] as? NSNumber)?.intValue ?? 0
    let modified = a[.modificationDate] as? Date
    guard t == .typeRegular, bytes <= maxBytes else { return Status(state: .skipped, bytes: bytes, modified: modified) }
    guard let data = fm.contents(atPath: file), !data.contains(0), let text = String(data: data, encoding: .utf8) else {
      return Status(state: .skipped, bytes: bytes, modified: modified)
    }
    return Status(state: hasNotes(text) ? .notes : .empty, bytes: bytes, modified: modified)
  }

  /// Zakłada folder (prawdziwy katalog) i plik z szablonu, gdy pliku nie ma; istniejący wpis (także dowiązanie) zostaje
  /// nietknięty. Zwraca ścieżkę pliku. Folder jako dowiązanie albo plik = `NotesSkillError.badPaths`.
  @discardableResult
  public static func ensure(folder: String, fm: FileManager = .default) throws -> String {
    try NotesSkill.makeRealDir(folder, fm: fm)
    let file = path(folder: folder)
    if (try? fm.attributesOfItem(atPath: file)) != nil { return file }
    // O_EXCL: plik, który w międzyczasie powstał (np. pomocnik notatek), wygrywa.
    let fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    if fd < 0 { if errno == EEXIST { return file }; throw NotesSkillError.io("create") }
    defer { close(fd) }
    let data = Data(text.utf8)
    let ok = data.withUnsafeBytes { p in write(fd, p.baseAddress, p.count) == p.count }
    if !ok { throw NotesSkillError.io("write") }
    return file
  }
}
