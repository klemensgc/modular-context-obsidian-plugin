// Lista kontrolna „Your Mac” i zgody (WP-ENABLER §3, §6): reduktor zdarzeń, werdykt, „następny krok” przy zgodach
// włączonych i wyłączonych, niespełnione zależności, nakładka aplikacji dla czterech wierszy `fixer: app`,
// widoczność wierszy danych, „Done in Terminal”; katalog i stan zgód (dane domyślnie wyłączone, niedostępne nigdy
// włączone), polecenia `consent set` i walidacja folderów `d.files`. Bez procesów.
import Foundation
@testable import MOCore
import Testing

/// Wiersz silnika jak z `check` (pola z tabeli §2.2).
func setupRow(_ id: SetupStepID, _ state: SetupState, detail: String = "") -> SetupStepRow {
  let s = id.spec
  return SetupStepRow(id: id, phase: s.phase, order: s.order, title: id.rawValue, state: state, detail: detail,
                      fixer: s.fixer, run: s.run, needs: s.consents.contains(.admin) ? [.admin, .network] : [],
                      consent: s.consents, deps: s.deps)
}

/// Lista z wierszy (wszystkie inne kroki pominięte).
func setupChecklist(_ rows: [SetupStepRow]) -> SetupChecklist {
  var c = SetupChecklist()
  c.apply(rows.map { .step($0) })
  return c
}

/// Pełna lista: wszystko `ok` poza podanymi.
func setupFullChecklist(_ except: [SetupStepID: SetupState]) -> SetupChecklist {
  setupChecklist(SetupStepID.allCases.map { setupRow($0, except[$0] ?? .ok) })
}

private let wszystkieTech: Set<SetupConsentID> = [.tools, .admin, .claude, .app, .obsidian]

@Suite struct SetupChecklistTests {
  @Test func werdyktPrzedCheckIPoNim() throws {
    #expect(SetupChecklist().verdict(consents: []) == .checking)
    var c = setupChecklist(SetupTranscript(output: SetupGolden.a1CheckBootstrap).steps)
    #expect(c.verdict(consents: wszystkieTech) == .left(2))
    c = setupFullChecklist([:])
    #expect(c.verdict(consents: wszystkieTech) == .ready)
    // `off` nie jest „do zrobienia”, `unknown` jest.
    c = setupFullChecklist([.gmail: .off, .repo: .unknown])
    #expect(c.verdict(consents: wszystkieTech.union([.gmail])) == .left(1))
    #expect(SetupCopy.thingsLeft(3) == "3 things left" && SetupCopy.thingsLeft(1) == "1 thing left")
  }

  @Test func wierszeDanychWidoczneTylkoPrzyZgodzie() throws {
    let c = setupFullChecklist([.fda: .missing, .gmail: .missing, .calendar: .missing])
    #expect(c.visibleRows(consents: wszystkieTech).map(\.id).contains(.fda) == false)
    #expect(c.verdict(consents: wszystkieTech) == .ready)
    #expect(c.verdict(consents: wszystkieTech.union([.whatsapp])) == .left(1))
    let ids = c.visibleRows(consents: [.gmail, .calendar]).map(\.id)
    #expect(ids.contains(.gmail) && ids.contains(.calendar) && !ids.contains(.fda))
    #expect(c.visibleRows(consents: [], phase: .bootstrap).count == 10)
    #expect(c.rows.map(\.id) == SetupStepID.allCases)
  }

  @Test func nastepnyKrokPrzyZgodachWlaczonych() throws {
    let c = setupChecklist(SetupTranscript(output: SetupGolden.a1CheckBootstrap).steps)
    // clt: brak, zależność mac ok, zgody t.tools + t.admin → Terminal.
    #expect(c.nextStep(consents: wszystkieTech) == .terminal(.clt))
    // brew czeka na clt (zależność), więc po pominięciu clt nie ma nic.
    #expect(c.nextStep(consents: wszystkieTech, skipping: [.clt]) == nil)
    #expect(c.fixability(.brew, consents: wszystkieTech) == .failure(.deps([.clt])))
    #expect(c.fixability(.mac, consents: wszystkieTech) == .failure(.nothingToDo))
  }

  @Test func nastepnyKrokPrzyZgodachWylaczonych() throws {
    let c = setupFullChecklist([.packages: .missing, .claude: .missing, .obsidian: .missing])
    #expect(c.nextStep(consents: wszystkieTech) == .engine(.packages))
    // Bez t.tools: packages odpada, następny jest claude.
    #expect(c.nextStep(consents: [.claude, .obsidian]) == .engine(.claude))
    #expect(c.fixability(.packages, consents: [.admin]) == .failure(.consent(["t.tools"])))
    // Bez żadnej zgody nie ma nic do zrobienia przez kolejkę.
    #expect(c.nextStep(consents: []) == nil)
    #expect(c.missingConsents(.clt, consents: [.tools]) == ["t.admin"])
  }

  @Test func nieznanaZgodaZawszeBlokuje() throws {
    var r = setupRow(.vault, .missing)
    r.unknownConsents = ["t.future"]
    let c = setupChecklist(SetupStepID.allCases.filter { $0 != .vault }.map { setupRow($0, .ok) } + [r])
    #expect(c.fixability(.vault, consents: Set(SetupConsentID.allCases)) == .failure(.consent(["t.future"])))
  }

  @Test func rodzajeNaprawy() throws {
    let c = setupFullChecklist([.daemon: .broken, .gmail: .missing, .clt: .missing, .mac: .ok])
    #expect(c.fixability(.daemon, consents: []) == .success(.app(.daemon)))
    #expect(c.fixability(.gmail, consents: [.gmail]) == .success(.human(.gmail)))
    #expect(c.fixability(.clt, consents: wszystkieTech) == .success(.terminal(.clt)))
    // Zależność `off` też blokuje.
    let d = setupFullChecklist([.obsidian: .off, .vault: .missing])
    #expect(d.fixability(.vault, consents: wszystkieTech) == .failure(.deps([.obsidian])))
  }

  @Test func nakladkaAplikacjiTylkoDlaCzterechWierszy() throws {
    var c = setupFullChecklist([.daemon: .unknown, .pluginOn: .unknown, .vault: .missing])
    c.overlay(.daemon, SetupAppProbe(state: .ok, detail: "Running."))
    c.overlay(.vault, SetupAppProbe(state: .ok, detail: "lie"))
    #expect(c.row(.daemon)?.state == .ok && c.row(.daemon)?.detail == "Running." && c.row(.daemon)?.level == .ok)
    #expect(c.row(.vault)?.state == .missing)
    // Nowy check nie zdejmuje nakładki.
    c.apply(.step(setupRow(.daemon, .broken)))
    #expect(c.row(.daemon)?.state == .ok)
    c.overlay(.daemon, nil)
    #expect(c.row(.daemon)?.state == .broken)
  }

  @Test func doneUaktualniaStanAleNieNaSucho() throws {
    var c = setupFullChecklist([.brewPath: .missing])
    c.apply(.done(SetupDoneEvent(id: "brew-path", ok: true, state: .ok, code: 0, ms: 1, ledger: true, dry: true, reason: nil)))
    #expect(c.row(.brewPath)?.state == .missing)
    c.apply(.done(SetupDoneEvent(id: "brew-path", ok: true, state: .ok, code: 0, ms: 1, ledger: true, dry: false, reason: nil)))
    #expect(c.row(.brewPath)?.state == .ok)
  }

  @Test func doneInTerminalIPrzejscieDoPrzewodnika() throws {
    var c = setupFullChecklist([.claudeLogin: .missing])
    #expect(c.doneInTerminal(.brew) && !c.doneInTerminal(.vault) && !c.doneInTerminal(.claudeLogin))
    #expect(!c.canContinueToTour)
    c.apply(.step(setupRow(.claudeLogin, .ok)))
    #expect(c.canContinueToTour)
  }

  @Test func rozjazdLevelZapamietany() throws {
    var r = setupRow(.clt, .missing)
    r.level = .fail
    let c = setupChecklist([r])
    #expect(c.levelMismatches == [.clt])
  }
}

// MARK: - zgody

private func catalog() -> [SetupConsentEvent] {
  SetupConsentID.allCases.map {
    SetupConsentEvent(id: $0.rawValue, group: $0.group, title: "T \($0.rawValue)", body: "B", unlocks: [], on: false,
                      defaultOn: $0.defaultOn, available: $0.isAvailable, at: "", source: "", scope: [])
  }
}

private func listed(_ id: SetupConsentID, on: Bool, source: String = "app", scope: [String] = []) -> SetupConsentEvent {
  SetupConsentEvent(id: id.rawValue, group: id.group, title: "", body: "", unlocks: [], on: on, defaultOn: false,
                    available: true, at: "2026-11-15T12:00:00Z", source: source, scope: scope)
}

private let reguła = SetupFolderRule(home: "/Users/jan", vault: "/Users/jan/Vaults/Moje", resolve: { $0 })

@Suite struct SetupConsentsTests {
  @Test func daneDomyslnieWylaczoneTechniczneZaznaczone() throws {
    let b = SetupConsentBook(catalog: catalog())
    #expect(b.consents.count == 13)
    #expect(b.onSet.isEmpty)
    // t.app tylko w Terminalu; Obsidian domyślnie wyłączony (jak w silniku).
    #expect(b.initialSelection() == [.tools, .admin, .claude])
    #expect(b.initialSelection(inApp: false) == [.tools, .admin, .claude, .app])
    #expect(b.fields(.data).map(\.id) == [.files, .gmail, .calendar, .whatsapp, .imessage, .notes, .slack, .telegram])
    #expect(b.fields(.data).filter { !$0.available }.map(\.id) == [.imessage, .notes, .slack, .telegram])
    #expect(!b.fields(.tech).map(\.id).contains(.app))
    #expect(b.canContinue)
  }

  @Test func listaNakladaStanBrakWierszaToWylaczone() throws {
    var b = SetupConsentBook(catalog: catalog(), list: [listed(.tools, on: true, source: "bootstrap"),
                                                         listed(.files, on: true, scope: ["/Users/jan/Projekty"]),
                                                         listed(.slack, on: true), listed(.gmail, on: false)])
    #expect(b.onSet == [.tools, .files])                                     // slack niedostępny — nigdy włączony
    #expect(b.consent(.tools)?.doneInTerminal == true)
    #expect(b.consent(.files)?.folders == ["/Users/jan/Projekty"])
    // Techniczna odznaczona jawnie nie wraca do domyślnego zaznaczenia.
    b.apply(list: [listed(.claude, on: false)])
    #expect(b.onSet.isEmpty)
    #expect(!b.initialSelection().contains(.claude))
    #expect(b.initialSelection().contains(.tools))
  }

  /// Po restarcie aplikacja buduje zgody z `consent list` i zaznacza je na nowo: cofnięte (zapis „off”) nie wracają,
  /// a samo otwarcie okna nie wysyła żadnego `consent set`.
  @Test func cofnietaZgodaPoRestarcieNieWraca() throws {
    let list = [listed(.tools, on: true, source: "bootstrap"), listed(.admin, on: true, source: "bootstrap"),
                listed(.claude, on: false), listed(.gmail, on: false), listed(.calendar, on: true),
                listed(.files, on: false), listed(.obsidian, on: false)]
    let b = SetupConsentBook(catalog: catalog(), list: list)
    let start = b.initialSelection()
    #expect(!start.contains(.gmail) && !start.contains(.claude) && !start.contains(.files) && !start.contains(.obsidian))
    #expect(start.contains(.calendar))
    let ch = try b.changes(to: start, folders: [], rule: reguła)
    #expect(ch.isEmpty, "\(ch)")
    #expect(!b.isOn(.gmail) && !b.onSet.contains(.claude))
  }

  @Test func zmianyToTylkoRoznice() throws {
    let b = SetupConsentBook(catalog: catalog(), list: [listed(.tools, on: true), listed(.claude, on: true)])
    let ch = try b.changes(to: [.tools, .gmail, .files, .slack], folders: ["~/Projekty", "/Users/jan/Dokumenty robocze"],
                           rule: reguła)
    #expect(ch == [.consentSet(.claude, on: false, paths: [], source: .app),
                   .consentSet(.files, on: true, paths: ["/Users/jan/Projekty", "/Users/jan/Dokumenty robocze"], source: .app),
                   .consentSet(.gmail, on: true, paths: [], source: .app)])
    #expect(try ch[1].arguments() == ["consent", "set", "d.files", "on", "--path", "/Users/jan/Projekty",
                                      "--path", "/Users/jan/Dokumenty robocze", "--source", "app"])
    #expect(throws: SetupPathError.noFolders) { try b.changes(to: [.files], folders: [], rule: reguła) }
  }

  @Test func folderyOdrzucaneWedlugParagrafu3() throws {
    let bad: [(String, SetupPathError)] = [
      ("", .empty),
      ("Projekty", .notAbsolute),
      ("/Users/jan", .isHome),
      ("~", .isHome),
      ("/Users/jan/", .isHome),
      ("/Users/other/Projekty", .outsideHome),
      ("/Users/jan/../other", .outsideHome),
      ("/", .outsideHome),
      ("/Users/jan/Library/Mail", .forbidden("~/Library")),
      ("/Users/jan/library", .forbidden("~/Library")),
      ("~/.ssh", .forbidden("~/.ssh")),
      ("/Users/jan/.claude/projects", .forbidden("~/.claude")),
      ("/Users/jan/.modular-context/setup", .forbidden("~/.modular-context")),
      ("/Users/jan/Vaults/Moje/notatki", .insideVault),
      ("/Users/jan/Vaults", .containsVault),
      ("/Users/jan/Pro\njekty", .badCharacters),
      ("/Users/jan/Pro\tjekty", .badCharacters),
      ("/Users/jan/x\u{202E}gpj.exe", .badCharacters),
    ]
    for (p, e) in bad { #expect(throws: e, "\(p)") { try reguła.folder(p) } }
    #expect(try reguła.folder("/Users/jan/Projekty/./A/../B/") == "/Users/jan/Projekty/B")
    #expect(try reguła.folder("~/Vaults-stare") == "/Users/jan/Vaults-stare")    // prefiks nazwy to nie zawieranie
    #expect(throws: SetupPathError.tooMany(11)) { try reguła.validate((0...10).map { "/Users/jan/F\($0)" }) }
    #expect(throws: SetupPathError.duplicate) { try reguła.validate(["/Users/jan/A", "/users/JAN/a"]) }
  }

  @Test func dowiazaniaRozwiazywanePrzedSprawdzeniem() throws {
    let r = SetupFolderRule(home: "/Users/jan", resolve: { $0 == "/Users/jan/skrot" ? "/Users/jan/Library/Messages" : $0 })
    #expect(throws: SetupPathError.forbidden("~/Library")) { try r.folder("/Users/jan/skrot") }
  }
}

// MARK: - poprawka weryfikatora 1: okno nie cofa zgody danej w Terminalu

extension SetupConsentsTests {
  /// `t.app` dana w Terminalu (`--source bootstrap`) nie jest w oknie pokazywana, więc nie jest częścią wyboru:
  /// para `initialSelection` → `changes` bez ruchu człowieka nie daje żadnego polecenia (wcześniej: `t.app off`).
  @Test func oknoNieCofaZgodyTAppZTerminala() throws {
    let b = SetupConsentBook(catalog: catalog(), list: [listed(.tools, on: true, source: "bootstrap"),
                                                         listed(.app, on: true, source: "bootstrap")])
    #expect(b.isOn(.app))
    let sel = b.initialSelection()
    #expect(!sel.contains(.app))
    let ch = try b.changes(to: sel, folders: [], rule: reguła)
    #expect(!ch.contains { if case let .consentSet(id, _, _, _) = $0 { return id == .app } else { return false } })
    #expect(ch == [.consentSet(.admin, on: true, paths: [], source: .app),
                   .consentSet(.claude, on: true, paths: [], source: .app)])
    // Po zapisie tych zmian stan zgadza się z wyborem: druga runda nie daje nic.
    let po = SetupConsentBook(catalog: catalog(), list: [listed(.tools, on: true, source: "bootstrap"),
                                                          listed(.app, on: true, source: "bootstrap"),
                                                          listed(.admin, on: true), listed(.claude, on: true),
                                                          listed(.obsidian, on: true)])
    #expect(try po.changes(to: po.initialSelection(), folders: [], rule: reguła).isEmpty)
    // Odznaczenie danej zgody nadal działa, `t.app` dalej nietknięta.
    #expect(try po.changes(to: po.initialSelection().subtracting([.claude]), folders: [], rule: reguła)
      == [.consentSet(.claude, on: false, paths: [], source: .app)])
    // Poza oknem (Terminal, `inApp: false`) `t.app` jest zwykłą zgodą i da się ją zmienić.
    #expect(try po.changes(to: po.initialSelection(inApp: false).subtracting([.app]), folders: [], rule: reguła,
                           source: .bootstrap, inApp: false)
      == [.consentSet(.app, on: false, paths: [], source: .bootstrap)])
  }
}
