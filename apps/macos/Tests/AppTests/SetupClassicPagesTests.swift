// Strony „What modularOS may do”, „Your vault”, „Installed by modularOS” i arkusz vaulta w nowym wyglądzie.
// Prawdziwa droga: kontroler okna (`SetupController`) z atrapą silnika (wykonawca zapisuje argv i odpowiada NDJSON,
// żaden proces nie startuje) i modele, które rysuje widok, z kliknięciem przez `SetupClassic.press` / `flip`.
// Twarde linie: przełącznik zgody nie zapisuje zgody (zapis tylko „Save”), „Save” bez zmian i przy złym folderze
// nieaktywny i nic nie zapisuje częściowo, budowniczy tylko z „Start” / „Build again”, cofnięcie z dokładnymi
// poleceniami przed „Undo”, vault zapisany tylko po „Use this vault”, żaden przycisk zmieniający Maca bez fokusu
// klawiatury (decyzja dla każdego przycisku, na każdej stronie, oraz przeszukanie źródeł okna).
import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MOCore
@testable import moduleONE

// MARK: - atrapa silnika

/// Wykonawca silnika bez procesu: zapisuje argv każdego wywołania i odpowiada z góry ustalonym NDJSON.
private final class FakeEngine: SetupProcessRunning, @unchecked Sendable {
  final class H: StreamingProcessHandle, @unchecked Sendable { func cancel() {}; var pid: Int32 { 0 } }
  private let lock = NSLock()
  private var _calls: [[String]] = []
  /// Wiersze `consent list --json` (stan zapisany).
  var list: [String]
  /// Przyjęte `consent set` zmieniają `list` (jak prawdziwy silnik).
  var applySets = false
  /// Numer (od 1) wywołania `consent set`, którego silnik odmawia (kod 1 i zdanie na stderr).
  var refuseSet: Int?
  private var sets = 0

  init(list: [String]) { self.list = list }

  var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }
  /// Wywołania, które coś zapisują (`consent set`, `config set`).
  var writes: [[String]] { calls.filter { $0.count > 1 && $0[1] == "set" } }

  static let start = #"{"v":1,"ev":"start","cmd":"consent","engine":"1.0.0","dry":false,"ts":"2026-11-15T12:00:00Z"}"#
  static let end = #"{"v":1,"ev":"end","cmd":"consent","exit":0,"counts":{"ok":0,"warn":0,"fail":0,"info":0},"ts":"2026-11-15T12:00:00Z"}"#

  static func consent(_ id: String, _ group: String, _ title: String, on: Bool = false, at: String = "",
                      scope: [String] = [], available: Bool = true) -> String {
    let s = scope.map { "\"\($0)\"" }.joined(separator: ",")
    return #"{"v":1,"ev":"consent","id":""# + id + #"","group":""# + group + #"","title":""# + title
      + #"","body":"b","unlocks":[],"on":"# + (on ? "true" : "false") + #","default":false,"available":"#
      + (available ? "true" : "false") + #","at":""# + at + #"","source":"app","scope":["# + s + "]}"
  }

  static let catalog = [consent("t.claude", "tech", "Set up Claude Code"), consent("t.obsidian", "tech", "Set up Obsidian and my vault"),
                        consent("d.files", "data", "Folders I choose"), consent("d.gmail", "data", "Gmail"),
                        consent("d.calendar", "data", "Google Calendar"), consent("d.whatsapp", "data", "WhatsApp")]

  func start(_ spec: StreamingProcessSpec, queue: DispatchQueue, onChunk: @escaping @Sendable (StreamingChunk) -> Void,
             completion: @escaping @Sendable (StreamingProcessResult) -> Void) -> StreamingProcessHandle {
    let a = spec.arguments
    lock.lock(); _calls.append(a); let listNow = list; lock.unlock()
    var out: [String]?
    var err: String?
    var code: Int32 = 0
    switch Array(a.prefix(2)) {
    case ["consent", "catalog"]: out = [Self.start] + Self.catalog + [Self.end]
    case ["consent", "list"]: out = [Self.start] + listNow + [Self.end]
    case ["consent", "set"]:
      lock.lock()
      sets += 1
      if sets == refuseSet {
        code = 1
        err = "consent \(a[2]): refused"
      } else if applySets, a.count > 3 {
        let id = a[2]
        list.removeAll { $0.contains("\"id\":\"" + id + "\"") }
        list.append(Self.consent(id, id.hasPrefix("t.") ? "tech" : "data", id, on: a[3] == "on", at: saved))
      }
      lock.unlock()
    case ["config", "set"], ["config", "get"]: out = nil
    default: code = 1
    }
    queue.async {
      if let err { onChunk(.stderr(Data((err + "\n").utf8))) }
      if let out { onChunk(.stdout(Data((out.joined(separator: "\n") + "\n").utf8))) }
      completion(StreamingProcessResult(termination: .exited(code), elapsedMs: 1, killed: false))
    }
    return H()
  }
}

private let saved = "2026-11-15T12:00:00Z"

@MainActor private func controller(_ e: FakeEngine) async -> SetupController {
  let c = SetupController(testClient: SetupEngineClient(executable: "/nonexistent/modularos-setup", environment: [:],
                                                        cwd: "/", runner: e))
  var loaded = false
  c.loadConsents { loaded = true }
  await until { loaded }
  return c
}

@MainActor private func until(_ cond: () -> Bool) async {
  for _ in 0..<500 where !cond() { try? await Task.sleep(nanoseconds: 20_000_000) }
}

@MainActor private func settle() async { try? await Task.sleep(nanoseconds: 250_000_000) }

// MARK: - stany do modeli

private let home = "/Users/demo"

private func permissions(changed: Bool = false) -> SetupPermissionsVM {
  var p = SetupPermissionsVM()
  p.tech = [.init(id: .claude, title: "Set up Claude Code", body: "Installs Claude Code.", on: true, doneInTerminal: false,
                  advanced: false),
            .init(id: .obsidian, title: "Set up Obsidian and my vault", body: "Installs Obsidian.", on: false,
                  doneInTerminal: false, advanced: false)]
  p.data = [.init(id: .files, title: "Folders I choose", body: "Reads folders.", on: true, doneInTerminal: false, advanced: false),
            .init(id: .gmail, title: "Gmail", body: "Reads mail.", on: true, doneInTerminal: false, advanced: false),
            .init(id: .calendar, title: "Google Calendar", body: "Reads events.", on: false, doneInTerminal: false, advanced: false),
            .init(id: .whatsapp, title: "WhatsApp", body: "Reads chats.", on: false, doneInTerminal: false, advanced: true,
                  enabled: false)]
  p.folders = [home + "/Notes"]
  p.saved = [.claude, .files, .gmail]
  p.changed = changed
  return p
}

/// Wszystkie stany stron S2 (oba tryby dają je przez `readyApp`).
private func pageStates() -> [SetupViewState] {
  var out: [SetupViewState] = []
  for page in [SetupPage.permissions, .vault] {
    var s = SetupViewState()
    s.page = page
    s.permissions = permissions(changed: true)
    s.vault.sources = SetupVaultVMBuilder.sources(consents: [.files, .gmail], folders: [home + "/Notes"], c: SetupChecklist(),
                                                  home: home)
    out.append(s)
  }
  var running = out[1]
  running.vault.mode = .running
  running.vault.stages = [SetupStageVM(id: "01-interview", agent: "Vault · Interview", detail: "Working.", level: .info,
                                       running: true)]
  out.append(running)
  var drafts = out[1]
  drafts.vault.mode = .drafts
  drafts.vault.totals = [("Draft notes", 4)]
  out.append(drafts)
  var inst = SetupViewState()
  inst.page = .installed
  inst.installed.rows = [.init(id: "claude|t", what: "Claude Code", when: "Nov 15, 12:04", canUndo: true, copy: "rm -f x")]
  out.append(inst)
  var confirm = inst
  confirm.installed.confirm = ("Claude Code", ["rm -f ~/.local/bin/claude"])
  out.append(confirm)
  var sheet = SetupViewState()
  sheet.page = .mac
  sheet.vaultSheet = SetupVaultSheetVM(createNew: true, name: "My vault", path: home + "/Vaults/My vault")
  out.append(sheet)
  var existing = sheet
  existing.vaultSheet = SetupVaultSheetVM(createNew: false, existingPath: home + "/Vaults/Old", path: home + "/Vaults/Old")
  out.append(existing)
  out.append(setupYourMac())
  return out
}

// MARK: - źródła okna

private let setupSources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Setup")

/// Kod pliku bez wierszy komentarza.
private func setupCode(_ name: String) throws -> String {
  try String(contentsOf: setupSources.appendingPathComponent(name), encoding: .utf8).components(separatedBy: "\n")
    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
}

private func matches(_ pattern: String, in text: String) throws -> Int {
  try NSRegularExpression(pattern: pattern).numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
}

/// Deklaracja od `head` do jej zamykającego nawiasu.
private func block(_ head: String, in code: String) throws -> String {
  let start = try #require(code.range(of: head))
  var depth = 0
  var seen = false
  var i = start.lowerBound
  while i < code.endIndex {
    if code[i] == "{" { depth += 1; seen = true }
    if code[i] == "}" { depth -= 1 }
    i = code.index(after: i)
    if seen && depth == 0 { break }
  }
  return String(code[start.lowerBound..<i])
}

/// Głębokość nawiasów `{` przed każdym wierszem równym `line` (po obcięciu spacji) w bloku.
private func depths(of line: String, in block: String) -> [Int] {
  var depth = 0
  var out: [Int] = []
  for l in block.components(separatedBy: "\n") {
    if l.trimmingCharacters(in: .whitespaces) == line { out.append(depth) }
    depth += l.filter { $0 == "{" }.count - l.filter { $0 == "}" }.count
  }
  return out
}

@Suite(.serialized) struct SetupClassicPagesTests {
  // MARK: zgody

  /// Przełącznik zgody zmienia tylko wybór w oknie: włączenie źródła i przełączenie zgody technicznej nie wołają
  /// silnika. Zapisuje dopiero „Save” (`.continueConsents`). Wyjątek z umowy produktu: wyłączenie ZAPISANEGO źródła
  /// danych działa od razu i tylko wyłącza (nigdy nie włącza niczego). Pada, gdy przełączenie zapisze zgodę.
  @Test @MainActor func przelacznikZmieniaTylkoWyborZapisTylkoSave() async throws {
    let e = FakeEngine(list: [FakeEngine.consent("t.claude", "tech", "Set up Claude Code", on: true, at: saved),
                              FakeEngine.consent("d.calendar", "data", "Google Calendar", on: true, at: saved)])
    let c = await controller(e)
    #expect(!c.view.permissions.changed, "bez zmian „Save” nie ma czego zapisać")
    #expect(!SetupClassicDataModel.make(c.view.permissions).save.enabled)
    // Klik w przełączniki tak, jak robi to widok.
    let data = SetupClassicDataModel.make(c.view.permissions)
    let gmail = try #require(data.groups.flatMap(\.rows).first { $0.id == "d.gmail" }?.toggle)
    SetupClassic.flip(gmail) { c.perform($0) }
    let claude = try #require(data.groups.flatMap(\.rows).first { $0.id == "t.claude" }?.toggle)
    SetupClassic.flip(claude) { c.perform($0) }
    await settle()
    #expect(e.writes.isEmpty, "przełączenie zapisało zgodę: \(e.writes)")
    #expect(c.view.permissions.changed)
    let save = SetupClassicDataModel.make(c.view.permissions).save
    #expect(save.enabled && save.action == .continueConsents && save.changesMac)
    SetupClassic.press(save) { c.perform($0) }
    await until { e.writes.count >= 2 }
    #expect(e.writes.contains(["consent", "set", "d.gmail", "on", "--source", "app"]), "\(e.writes)")
    #expect(e.writes.contains(["consent", "set", "t.claude", "off", "--source", "app"]), "\(e.writes)")
    // Wyłączenie zapisanego źródła danych: od razu, tylko „off”, a strona mówi prawdę o notatkach. W trakcie zapisu
    // przełączniki są nieaktywne, więc najpierw koniec zapisu.
    await until { !c.view.permissions.saving }
    #expect(!c.view.permissions.saving)
    let before = e.writes.count
    let cal = try #require(SetupClassicDataModel.make(c.view.permissions).groups.flatMap(\.rows).first { $0.id == "d.calendar" })
    #expect(cal.lines.map(\.text).contains(SetupCopy.Classic.revokeNow))
    SetupClassic.flip(try #require(cal.toggle)) { c.perform($0) }
    await until { e.writes.count > before }
    #expect(Array(e.writes.dropFirst(before)) == [["consent", "set", "d.calendar", "off", "--source", "app"]])
    await until { c.view.permissions.note != nil }
    #expect(c.view.permissions.note == SetupCopy.revokedNote)
  }

  /// „Save” przy złym folderze: nieaktywny w oknie, a wymuszony zapis nie zapisuje NICZEGO (także zmiany Gmaila),
  /// tylko mówi przy wierszu folderów, co jest nie tak.
  @Test @MainActor func saveZlyFolderNicNieZapisuje() async throws {
    let bad = NSHomeDirectory() + "/Library/mo-test-" + UUID().uuidString
    let e = FakeEngine(list: [FakeEngine.consent("d.files", "data", "Folders I choose", on: true, at: saved, scope: [bad])])
    let c = await controller(e)
    c.perform(.toggleConsent(.gmail, true))
    let m = SetupClassicDataModel.make(c.view.permissions)
    #expect(!m.save.enabled, "brakujący folder blokuje „Save”")
    #expect(m.saveLines.map(\.text) == [SetupCopy.Classic.saveMissingFolder])
    c.perform(.continueConsents)
    await settle()
    #expect(e.writes.isEmpty, "\(e.writes)")
    let err = try #require(c.view.permissions.folderError)
    let files = try #require(SetupClassicDataModel.make(c.view.permissions).groups.flatMap(\.rows).first { $0.id == "d.files" })
    #expect(files.folderLines.contains(ClassicLine(err, .red)))
    #expect(!SetupClassicDataModel.make(c.view.permissions).save.enabled)
  }

  /// Silnik odmawia w połowie listy `consent set` (atrapa: drugie wywołanie) albo od razu (pierwsze): okno czyta
  /// zapisany stan na nowo (`consent list` po odmowie), zdanie przy „Save” mówi po ludzku, czy coś się zapisało,
  /// pod nim powód od silnika, a ponowny „Save” zapisuje tylko resztę. Pada, gdy okno po odmowie milczy albo
  /// pokazuje stan sprzed zapisu.
  @Test @MainActor func zapisPrzerwanyMowiCoZapisaneIPokazujeZapisanyStan() async throws {
    for refuse in [2, 1] {
      let e = FakeEngine(list: [FakeEngine.consent("t.claude", "tech", "Set up Claude Code", on: true, at: saved)])
      e.applySets = true
      e.refuseSet = refuse
      let c = await controller(e)
      c.perform(.toggleConsent(.gmail, true))
      c.perform(.toggleConsent(.calendar, true))
      let save = SetupClassicDataModel.make(c.view.permissions).save
      #expect(save.enabled)
      SetupClassic.press(save) { c.perform($0) }
      await until { e.writes.count >= refuse && !c.view.permissions.saving }
      #expect(e.writes == Array([["consent", "set", "d.gmail", "on", "--source", "app"],
                                 ["consent", "set", "d.calendar", "on", "--source", "app"]].prefix(refuse)), "\(e.writes)")
      // Stan przeczytany na nowo po odmowie.
      let refused = try #require(e.calls.lastIndex { Array($0.prefix(2)) == ["consent", "set"] })
      #expect(e.calls[(refused + 1)...].contains { Array($0.prefix(2)) == ["consent", "list"] }, "\(e.calls)")
      #expect(c.view.permissions.saved == (refuse == 2 ? [.claude, .gmail] : [.claude]))
      let m = SetupClassicDataModel.make(c.view.permissions)
      let sentence = refuse == 2 ? SetupCopy.Classic.savePartial : SetupCopy.Classic.saveNone
      #expect(m.saveLines.first == ClassicLine(sentence, .amber), "\(m.saveLines)")
      // Pod nim tytuł źródła po ludzku, bez identyfikatora i bez surowego powodu silnika; stan błędu w osobnym polu.
      let notSaved = SetupCopy.Classic.notSaved(refuse == 2 ? "Google Calendar" : "Gmail")
      #expect(m.saveLines.count == 2 && m.saveLines[1].text == notSaved, "\(m.saveLines)")
      #expect(!m.saveLines.contains { $0.text.contains("d.gmail") || $0.text.contains("d.calendar") || $0.text.contains("refused") }, "\(m.saveLines)")
      #expect(c.view.permissions.saveFailure == SetupPermissionsVM.SaveFailure(partial: refuse == 2, detail: notSaved))
      #expect(c.view.permissions.note == nil)
      #expect(m.notes.isEmpty, "\(m.notes)")
      // Zapisane źródło mówi o natychmiastowym wyłączeniu; niezapisane nie.
      let gmail = try #require(m.groups.flatMap(\.rows).first { $0.id == "d.gmail" })
      #expect(gmail.lines.map(\.text).contains(SetupCopy.Classic.revokeNow) == (refuse == 2))
      // Ponowny „Save” zapisuje tylko to, czego brakuje.
      #expect(m.save.enabled)
      e.refuseSet = nil
      let before = e.writes.count
      SetupClassic.press(m.save) { c.perform($0) }
      await until { e.writes.count >= 2 && !c.view.permissions.saving }
      #expect(Array(e.writes.dropFirst(before)).map { $0[2] } == (refuse == 2 ? ["d.calendar"] : ["d.gmail", "d.calendar"]))
      #expect(c.view.permissions.saved == [.claude, .gmail, .calendar])
      #expect(SetupClassicDataModel.make(c.view.permissions).saveLines == [ClassicLine(SetupCopy.Classic.saveNothing)])
      #expect(c.view.permissions.saveFailure == nil)
    }
  }

  /// Model „Save”: aktywny tylko przy zmianach, bez błędu folderu i nie w trakcie zapisu.
  @Test func saveAktywnyTylkoPrzyZmianach() {
    #expect(!SetupClassicDataModel.make(permissions(changed: false)).save.enabled)
    #expect(SetupClassicDataModel.make(permissions(changed: true)).save.enabled)
    var e = permissions(changed: true)
    e.folderError = "Pick a folder inside your home folder."
    #expect(!SetupClassicDataModel.make(e).save.enabled)
    var m = permissions(changed: true)
    m.missingFolders = [home + "/Notes"]
    #expect(!SetupClassicDataModel.make(m).save.enabled)
    var s = permissions(changed: true)
    s.saving = true
    #expect(!SetupClassicDataModel.make(s).save.enabled)
  }

  // MARK: lista stron

  /// Gotowa aplikacja: bez osobnej strony zgód, przełączniki przy źródłach na „Your vault” (także gdy ktoś poprosi
  /// o stronę zgód). Budowa ze źródeł: cztery strony. W obu trybach te same akcje zgód (żadna funkcja nie znika).
  @Test func listaStronWObuTrybach() {
    #expect(SetupPage.sidebar(readyApp: true) == [.mac, .vault, .installed])
    #expect(SetupPage.sidebar(readyApp: false) == [.mac, .permissions, .vault, .installed])
    var s = SetupViewState()
    s.page = .permissions
    s.permissions = permissions(changed: true)
    #expect(SetupClassic.selected(s, readyApp: true) == .vault)
    #expect(SetupClassic.selected(s, readyApp: false) == .permissions)
    let source = SetupClassicPages.buttons(s, readyApp: false).map(\.action) + SetupClassicPages.toggles(s, readyApp: false).map(\.action)
    let ready = SetupClassicPages.buttons(s, readyApp: true).map(\.action) + SetupClassicPages.toggles(s, readyApp: true).map(\.action)
    #expect(!source.isEmpty)
    for a in source { #expect(ready.contains(a), "\(a) brak w gotowej aplikacji") }
    #expect(source.contains(.continueConsents) && source.contains(.addFolder) && source.contains(.removeFolder(home + "/Notes")))
    // Budowa ze źródeł: strona „Your vault” prowadzi do strony zgód.
    s.page = .vault
    #expect(SetupClassicPages.buttons(s, readyApp: false).contains { $0.action == .page(.permissions) })
    #expect(SetupClassicPages.toggles(s, readyApp: false).isEmpty)
  }

  /// Każde źródło ma jedno zdanie po ludzku (co modularOS z nim zrobi); zdanie o konektorach i o danych do autorów
  /// zawsze w sekcji; WhatsApp i źródła spoza wydania wyszarzone, bez przełącznika, z „Coming later”.
  @Test func zrodlaJednoZdanieIComingLater() {
    for loadError in [nil, "Update modularOS."] as [String?] {
      var p = permissions()
      p.loadError = loadError
      let m = SetupClassicDataModel.make(p)
      #expect(m.connectors.text == SetupCopy.Classic.connectorsLine)
      #expect(m.footer.text == SetupCopy.consentsFooter)
    }
    let m = SetupClassicDataModel.make(permissions(), home: home)
    let rows = m.groups.flatMap(\.rows)
    for id in [SetupConsentID.claude, .obsidian, .files, .gmail] {
      let r = rows.first { $0.id == id.rawValue }
      #expect(r?.lines.first?.text == SetupCopy.Classic.consentLine(id))
      let sentence = SetupCopy.Classic.consentLine(id)
      #expect(sentence.hasSuffix(".") && sentence.dropLast().components(separatedBy: ". ").count == 1, "\(id)")
    }
    #expect(SetupCopy.Classic.consentLine(.files).contains("vault"), "foldery mówią, dokąd trafia wynik")
    for name in SetupCopy.Classic.comingLaterSources {
      let r = rows.first { $0.title == name }
      #expect(r?.toggle == nil && r?.dimmed == true && r?.lines.map(\.text) == [SetupCopy.Classic.comingLater], "\(name)")
    }
    #expect(rows.first { $0.id == "d.whatsapp" } == nil, "WhatsApp tylko jako wyszarzony wiersz")
    // Wiersz folderu: ścieżka raz (w tytule), bez powtórzenia w opisie.
    let files = rows.first { $0.id == "d.files" }
    #expect(files?.folders.map(\.title) == ["~/Notes"])
  }

  // MARK: budowniczy

  /// Budowniczy rusza wyłącznie z „Start” / „Build again”: jedyne przyciski z `.startBuilder`, główne wyglądem, bez
  /// fokusu klawiatury. Zdania blokad bez zmian treści.
  @Test func budowniczyTylkoZPrzycisku() {
    for (i, s) in pageStates().enumerated() {
      for ready in [true, false] {
        for b in SetupClassicPages.buttons(s, readyApp: ready) where b.action == .startBuilder {
          #expect([SetupCopy.start, SetupCopy.buildAgain].contains(b.label), "\(i) \(b.label)")
          #expect(b.changesMac && !SetupClassic.takesKeyboardFocus(b))
        }
      }
    }
    var s = pageStates()[1]
    s.vault.canStart = false
    s.vault.startBlocked = SetupCopy.builderNeedsVault
    let p = SetupClassicVaultModel.make(s, readyApp: true)
    #expect(p.buildLines.first == ClassicLine(SetupCopy.builderNeedsVault, .amber))
    #expect(p.buttons.first { $0.action == .startBuilder }?.enabled == false)
    // Bez Pythona i Gita: jedno zdanie bez poleceń Terminala.
    s.mac.rows = [SetupRowVM(id: "vault", title: "Your vault", detail: "Not available in this build without Python 3.10 or newer and Git. Run xcode-select --install in Terminal and install Python from python.org, then press Check again.", level: .info)]
    let t = SetupClassicVaultModel.make(s, readyApp: true)
    #expect(t.missingTools?.text == SetupCopy.Classic.vaultNoTools)
    #expect(!SetupCopy.Classic.vaultNoTools.contains("Terminal") && !SetupCopy.Classic.vaultNoTools.contains("xcode-select"))
  }

  /// Prawdziwy kontroler z atrapą: przejście na stronę „Your vault”, powrót na inne strony, otwarcie i zamknięcie arkusza
  /// vaulta nie uruchamiają budowniczego (ani `builder prepare`, ani zdania blokady, które daje próba startu).
  @Test @MainActor func budowniczyNieStartujeSam() async throws {
    let e = FakeEngine(list: [])
    let c = await controller(e)
    for p in [SetupPage.vault, .mac, .installed, .vault, .permissions, .vault] { SetupClassic.select(p) { c.perform($0) } }
    c.perform(.changeVault)
    c.perform(.sheetCancel)
    await settle()
    #expect(c.view.vault.message == nil, "\(String(describing: c.view.vault.message))")
    #expect(!e.calls.contains { $0.first == "builder" }, "\(e.calls)")
    // Kontrola: klik w „Start” to próba startu (tu zablokowana, bo vault nie jest gotowy).
    let start = try #require(SetupClassicVaultModel.make(c.view, readyApp: true).buttons.first { $0.action == .startBuilder })
    #expect(!start.enabled, "vault nie jest gotowy: „Start” nieaktywny ze zdaniem blokady")
    c.perform(start.action)
    #expect(c.view.vault.message == SetupCopy.builderNeedsVault)
  }

  // MARK: cofanie i arkusz vaulta

  /// „Undo…” tylko otwiera arkusz; arkusz pokazuje dokładne polecenia; cofa wyłącznie „Undo”; „Cancel” to
  /// `.cancelUndo`. Ostrzeżenie (Homebrew) stoi w arkuszu przed „Undo”.
  @Test func cofanieZPodgladem() throws {
    var s = pageStates()[4]
    let list = SetupClassicInstalledModel.make(s.installed)
    let open = try #require(list.rows.first?.buttons.first { $0.label == SetupCopy.Classic.undo })
    #expect(open.action == .undo("claude|t") && !open.changesMac)
    #expect(list.rows.first?.when == "Nov 15, 12:04")
    s.installed.confirm = ("Homebrew", ["/bin/bash -c uninstall.sh", "rm -rf /opt/homebrew"])
    s.installed.confirmWarning = SetupCopy.undoWarning(.brew)
    let p = SetupClassicInstalledModel.make(s.installed)
    let sheet = try #require(p.confirm)
    #expect(sheet.commands == "$ /bin/bash -c uninstall.sh\n$ rm -rf /opt/homebrew")
    #expect(sheet.warning?.text == SetupCopy.undoWarning(.brew))
    #expect(sheet.buttons.map(\.action) == [.confirmUndo, .cancelUndo])
    #expect(p.allButtons.filter { $0.action == .confirmUndo }.count == 1)
    let undo = sheet.buttons[0]
    #expect(undo.changesMac && !SetupClassic.takesKeyboardFocus(undo) && undo.label == SetupCopy.undoConfirmRun)
    var done: [SetupAction] = []
    SetupClassic.press(sheet.buttons[1]) { done.append($0) }
    #expect(done == [.cancelUndo])
    #expect(!SetupColumnModel.changesMac(.cancelUndo) && !SetupColumnModel.changesMac(.sheetCancel))
  }

  /// Arkusz vaulta: rodzaj, nazwa i wybór folderu niczego nie zapisują; „Cancel” zamyka bez zapisu; zapis
  /// (`config set vault.path`) dopiero po „Use this vault”.
  @Test @MainActor func arkuszVaultaZapisujeTylkoPoUseThisVault() async throws {
    let e = FakeEngine(list: [])
    let c = await controller(e)
    let name = "mo-test-vault-" + UUID().uuidString
    c.perform(.changeVault)
    c.perform(.sheetMode(false))
    c.perform(.sheetMode(true))
    c.perform(.sheetName(name))
    let sheet = SetupClassicVaultSheetModel.make(try #require(c.view.vaultSheet))
    #expect(sheet.allButtons.filter { $0.action == .sheetSave }.map(\.label) == [SetupCopy.useThisVault])
    c.perform(.sheetCancel)
    await settle()
    #expect(e.writes.isEmpty && c.view.vaultSheet == nil, "\(e.writes)")
    c.perform(.changeVault)
    c.perform(.sheetName(name))
    let open = try #require(c.view.vaultSheet)
    let use = try #require(SetupClassicVaultSheetModel.make(open).buttons.first { $0.action == .sheetSave })
    #expect(use.enabled && use.changesMac && !SetupClassic.takesKeyboardFocus(use))
    SetupClassic.press(use) { c.perform($0) }
    await until { !e.writes.isEmpty }
    let w = try #require(e.writes.first)
    #expect(Array(w.prefix(3)) == ["config", "set", "vault.path"] && w.last?.hasSuffix("/" + name) == true, "\(w)")
  }

  /// Strona otwarta przez `modularos show this-mac` (znacznik `app.show`): zdanie o wołającym pod tytułem tylko na
  /// tej stronie, do zamknięcia okna; zamknięcie zdejmuje znacznik. Strona bez prośby nie ma zdania.
  @Test @MainActor func stronaZProsbyAgentaMowiKtoProsil() async throws {
    let c = await controller(FakeEngine(list: []))
    let requests = AgentShowRequests()
    c.showRequestFor = { requests.request(for: $0) }
    c.clearShowRequest = { requests.clear($0) }
    c.show(page: .mac)
    c.noteShowRequest(requested: .mac)
    #expect(c.agentShown == nil, "okno otwarte przez osobę: bez zdania")
    let r = AgentShowRequest(screen: "this-mac", caller: .claude)
    requests.mark(r)
    c.noteShowRequest(requested: .mac)
    #expect(c.agentShown == r.sentence && r.sentence.hasPrefix("Claude"))
    c.perform(.page(.permissions))
    #expect(c.agentShown == nil, "inna strona: bez zdania")
    c.perform(.page(.mac))
    #expect(c.agentShown == r.sentence)
    // Prawdziwa droga zamknięcia: `SetupWindow.windowWillClose` woła `windowClosed()` (bez okna na ekranie; wyjście
    // tej kopii podmienione, gdyby stan zamknięcia go wymagał).
    var quits = 0
    c.terminateApp = { quits += 1 }
    c.windowClosed()
    #expect(c.agentShown == nil && requests.request(for: "this-mac") == nil, "zamknięcie okna zdejmuje znacznik")
    // Ponowne otwarcie przez osobę: bez zdania.
    c.show(page: .mac)
    c.noteShowRequest(requested: .mac)
    #expect(c.agentShown == nil)
    _ = quits
    #expect(SetupController.showScreen(.installed) == "installed" && SetupController.showScreen(.permissions) == "sources")
  }

  // MARK: twarda linia: fokus klawiatury

  /// Decyzja fokusu dla KAŻDEGO przycisku zmieniającego Maca na każdej stronie (S1 i S2, oba tryby, arkusze).
  /// Pada, gdy którykolwiek z nich może dostać fokus klawiatury (Tab, potem spacja).
  @Test func przyciskZmieniajacyMacaNigdyBezKlikniecia() {
    var seen = Set<String>()
    for s in pageStates() {
      for ready in [true, false] {
        for b in SetupClassicPages.buttons(s, readyApp: ready) {
          #expect(SetupClassic.takesKeyboardFocus(b) == !b.changesMac, "\(b.label)")
          if b.changesMac { seen.insert(String(describing: b.action).components(separatedBy: "(").first ?? "") }
        }
      }
    }
    for want in ["continueConsents", "startBuilder", "confirmUndo", "sheetSave", "fix", "fixEverything"] {
      #expect(seen.contains(want), "brak przycisku \(want) w przeglądzie: \(seen)")
    }
    // Zwykłe przyciski dalej z fokusem (decyzja nie jest stałą).
    #expect(SetupClassic.takesKeyboardFocus(SetupClassicButton(label: "Cancel", action: .sheetCancel)))
  }

  /// Źródła okna: jedyny przełącznik zgody w plikach Setup* zmienia wybór wyłącznie przez `SetupClassic.flip`
  /// (przełączenie nigdy samo nie zapisuje zgody), a jedyny inny przełącznik to „Show each step”; widok zgód zawsze
  /// rysuje zdanie o konektorach i stopkę o danych do autorów; arkusz „Undo this?” zawsze rysuje pudełko z poleceniami.
  /// Pada po ominięciu `flip`, po ukryciu albo usunięciu tych zdań i po usunięciu pudełka.
  @Test func zrodlaPrzelacznikZgodyIZdaniaZawsze() throws {
    let files = try FileManager.default.contentsOfDirectory(atPath: setupSources.path).filter { $0.hasPrefix("Setup") }
    var toggles: [String] = []
    var any = 0
    for n in files {
      let code = try setupCode(n)
      any += try matches(#"(?<![A-Za-z0-9_])Toggle\s*\("#, in: code)
      toggles += code.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.contains("Toggle(isOn:") }
    }
    let consent = "Toggle(isOn: Binding(get: { toggle.on }, set: { _ in SetupClassic.flip(toggle, perform: perform) })) {"
    let showEachStep = "Toggle(isOn: Binding(get: { on }, set: { perform(.showMeFirst($0)) })) {"
    #expect(any == toggles.count, "przełącznik inną drogą niż Toggle(isOn:")
    #expect(toggles.filter { $0 == consent }.count == 1, "\(toggles)")
    #expect(toggles.allSatisfy { $0 == consent || $0 == showEachStep }, "\(toggles)")
    // Widok zgód: zdanie o konektorach i stopka bezwarunkowo (bezpośrednio w VStack sekcji, nie pod `if`).
    let data = try block("struct SetupClassicConsentsView", in: try setupCode("SetupClassicData.swift"))
    for line in ["ClassicLines(lines: [consents.connectors]).padding(.top, 8)",
                 "ClassicLines(lines: [consents.footer]).padding(.top, 14)"] {
      #expect(depths(of: line, in: data) == [3], "\(line)")
    }
    // Arkusz „Undo this?”: pudełko z dokładnymi poleceniami zawsze, gdy są polecenia.
    let undo = try block("struct SetupClassicUndoSheetView", in: try setupCode("SetupClassicInstalled.swift"))
    #expect(depths(of: "if let c = sheet.commands { ClassicCommandBox(text: c) }", in: undo) == [3])
  }

  /// Źródła okna: jedyny przycisk akcji powstaje w `SetupClassicButtonView` i ma fokus z decyzji
  /// `SetupClassic.takesKeyboardFocus` (dokładnie jedno `.focusable(` w tym widoku); nigdzie w SetupClassic*
  /// `.focusable()` ani `.focusable(true)`; przełączniki zgód bez fokusu. Pada po usunięciu albo nadpisaniu ochrony.
  @Test func zrodlaOchronaFokusu() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/moduleONE/Setup")
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("SetupClassic") }
    #expect(names.count >= 7, "\(names)")
    var buttons = 0
    for n in names {
      let text = try String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)
      let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
      let re = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])Button\s*[({]"#)
      let b = re.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
      if n == "SetupClassicView.swift" {
        #expect(code.contains(".focusable(SetupClassic.takesKeyboardFocus(button))"))
        #expect(code.contains("Button { SetupClassic.press(button, perform: perform) }"))
        #expect(code.contains("Button { SetupClassic.select(p, perform: perform) }"))
      }
      buttons += b
      if code.contains("Toggle(isOn:") && n == "SetupClassicData.swift" { #expect(code.contains(".focusable(false)")) }
      #expect(try matches(#"\.focusable\(\s*(true\s*)?\)"#, in: code) == 0, "\(n): .focusable() albo .focusable(true)")
    }
    #expect(buttons == 2, "przycisk akcji poza SetupClassicButtonView (\(buttons))")
    let view = try block("struct SetupClassicButtonView", in: try setupCode("SetupClassicView.swift"))
    #expect(try matches(#"\.focusable\("#, in: view) == 1, "w SetupClassicButtonView ma być dokładnie jedno .focusable(")
    #expect(view.contains(".focusable(SetupClassic.takesKeyboardFocus(button))"))
  }

  /// Prawdziwy widok nowych stron w prawdziwym oknie klasycznym: rysowanie, Enter, spacja, ⌘Enter i Tab nie dają
  /// żadnej akcji (ani zapisu zgód, ani startu budowniczego, ani cofnięcia, ani zapisu vaulta).
  @Test @MainActor func klawiszeNicNieUruchamiajaNaNowychStronach() throws {
    var done: [SetupAction] = []
    for (i, state) in pageStates().enumerated() {
      for ready in [true, false] where i < 2 || ready {
        let w = SettingsPanelWindow.classic(size: WindowTokens.Classic.size, title: SetupCopy.Classic.windowTitle)
        let host = SetupClassicHost(rootView: AnyView(SetupClassicView(state: state, perform: { done.append($0) }, readyApp: ready)))
        w.contentView = host
        w.stageKeyAndFront()
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        #expect(w.defaultButtonCell == nil)
        for (chars, code, mods) in [("\r", UInt16(36), NSEvent.ModifierFlags()), (" ", 49, []), ("\r", 36, [.command]),
                                    ("\t", 48, []), (" ", 49, []), ("\t", 48, []), ("\r", 36, [])] {
          guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0,
                                         windowNumber: w.windowNumber, context: nil, characters: chars,
                                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { continue }
          _ = w.performKeyEquivalent(with: e)
          w.sendEvent(e)
          RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        let writes = done.filter { a in
          if case .toggleConsent = a { return true }
          return SetupColumnModel.changesMac(a)
        }
        #expect(writes.isEmpty, "\(i) ready=\(ready): \(done)")
        w.close()
      }
    }
  }
}
