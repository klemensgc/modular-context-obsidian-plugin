// Sterownik próby integracyjnej okna „Set Up This Mac” (scripts/test-setup-piaskownica.sh): PRAWDZIWY silnik
// `modularos-setup` przez `SetupEngineClient` i `StreamingProcess` (te same klasy co okno), w piaskownicy z atrapami.
// Tylko publiczne API MOCore. Terminala nie otwiera: plik .command jest zapisany do katalogu piaskownicy i sprawdzony
// przez `bash -n`. Kod 0 = wszystkie sprawdzenia zielone.
import Foundation
import MOCore

let pe = ProcessInfo.processInfo.environment
guard let engine = pe["SP_ENGINE"], let home = pe["SP_HOME"], let appDir = pe["SP_APPDIR"] else {
  FileHandle.standardError.write(Data("brak SP_ENGINE, SP_HOME albo SP_APPDIR\n".utf8))
  exit(2)
}
guard pe["MO_SETUP_SANDBOX_ONLY"] == "1", let root = pe["MO_SETUP_ROOT"], root.hasPrefix("/private/tmp/"),
      home.hasPrefix("/private/tmp/") else {
  FileHandle.standardError.write(Data("sterownik pracuje tylko w piaskownicy /private/tmp\n".utf8))
  exit(2)
}
// Środowisko silnika jak w oknie (lista dozwolona) plus zmienne atrap — wyłącznie w tym sterowniku.
var engEnv = SetupEngineLocator.environment(from: pe)
for k in ["MO_STUB_STATE", "MO_STUB_LOG", "MO_STUB_DIR", "MO_SETUP_VAULT_DIR", "MO_SETUP_WAIT"] { engEnv[k] = pe[k] }
let client = SetupEngineClient(executable: engine, environment: engEnv, cwd: home, runner: StreamingProcess())
let callsLog = pe["MO_STUB_LOG"] ?? ""

var fails = 0
var checks = 0
func check(_ ok: Bool, _ what: String) {
  checks += 1
  print(ok ? "  ok   \(what)" : "  FAIL \(what)")
  if !ok { fails += 1 }
}
func section(_ s: String) { print("— \(s)") }

/// Jedno wywołanie silnika, synchronicznie (zdarzenia na żywo liczone osobno).
func run(_ inv: SetupInvocation) -> (SetupEngineOutcome, SetupTranscript, Int) {
  let sem = DispatchSemaphore(value: 0)
  let box = Box()
  client.start(inv, onEvent: { _ in box.live += 1 }, completion: { o, t in
    box.outcome = o
    box.transcript = t
    sem.signal()
  })
  sem.wait()
  return (box.outcome!, box.transcript, box.live)
}
final class Box: @unchecked Sendable {
  var outcome: SetupEngineOutcome?
  var transcript = SetupTranscript()
  var live = 0
}
func exitOf(_ o: SetupEngineOutcome) -> Int32 {
  switch o {
  case let .finished(e): return e.exit
  case let .plain(x, _): return x
  default: return -1
  }
}
func changes() -> [String] {
  ((try? String(contentsOfFile: callsLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    .filter { $0.hasPrefix("CHANGE") }
}

// MARK: strona Permissions

section("Permissions: consent catalog | list --json, zapis --source app")
let (oc, cat, liveCat) = run(.consentCatalog)
check(exitOf(oc) == 0 && liveCat > 0, "consent catalog --json: kod 0, zdarzenia na żywo (\(liveCat))")
var book = SetupConsentBook(catalog: SetupConsentBook.events(cat))
check(book.consents.count == 13, "13 zgód w katalogu (jest \(book.consents.count))")
check(book.fields(.tech).map(\.id) == [.tools, .admin, .claude, .obsidian], "grupa techniczna bez t.app (tylko w Terminalu)")
check(book.fields(.data).filter(\.available).map(\.id) == [.files, .gmail, .calendar, .whatsapp], "cztery źródła danych dostępne")
check(book.fields(.data).filter { !$0.available }.count == 4, "cztery źródła niedostępne")
check(book.initialSelection() == [.tools, .admin, .claude, .obsidian], "domyślnie: techniczne tak, dane nie")
check(book.consent(.gmail)?.body.contains("never sends") == true, "teksty z silnika (d.gmail)")

let projects = home + "/Documents/Projects"
try? FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
let rule = SetupFolderRule(home: home)
let want = book.initialSelection().union([.files, .gmail])
let ch = (try? book.changes(to: want, folders: [projects], rule: rule)) ?? []
check(ch.count == 6, "zmiany: 4 techniczne + d.files + d.gmail (jest \(ch.count))")
for inv in ch {
  let (o, t, _) = run(inv)
  check(exitOf(o) == 0, "consent set: \((try? inv.arguments().dropFirst(2).prefix(2).joined(separator: " ")) ?? "?") → 0\(t.stderrTail.isEmpty ? "" : " (" + t.stderrTail + ")")")
}
let (ol, list, _) = run(.consentList)
book.apply(list: SetupConsentBook.events(list))
check(exitOf(ol) == 0 && book.isOn(.files) && book.isOn(.gmail) && !book.isOn(.calendar), "consent list: foldery i Gmail włączone, Kalendarz nie")
check(book.consent(.files)?.folders.map { $0.hasSuffix("/Documents/Projects") } == [true], "zakres d.files = wskazany folder")
check(book.consent(.tools)?.source == .app, "źródło zgody: app")
let bad = try? SetupInvocation.consentSet(.files, on: true, paths: [home + "/Library"], source: .app).arguments()
let (ob, tb, _) = run(.consentSet(.files, on: true, paths: [home + "/Library"], source: .app))
check(bad != nil && exitOf(ob) == 2 && !tb.stderrTail.isEmpty, "zły folder (~/Library): silnik odmawia kodem 2, okno dostaje stderr")

// MARK: strona Your Mac

section("Your Mac: check --phase all przez SetupSession (zakres okna, K-9)")
var s = SetupSession(consents: book.onSet, showMeFirst: false, scope: .appWindow)
var terminalSteps: [SetupStepID] = []
func drive(_ fx: [SetupSessionEffect]) {
  var queue = fx
  while !queue.isEmpty {
    let e = queue.removeFirst()
    switch e {
    case let .invoke(t, inv):
      let sem = DispatchSemaphore(value: 0)
      let box = Box()
      client.start(inv, onEvent: { ev in
        DispatchQueue.main.async { _ = s.handle(.engineEvent(token: t, ev)) }
      }, completion: { o, tr in
        box.outcome = o
        box.transcript = tr
        sem.signal()
      })
      while sem.wait(timeout: .now() + 0.01) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      queue += s.handle(.engineFinished(token: t, box.outcome!))
    case let .openTerminal(id): terminalSteps.append(id)
    default: break
    }
  }
}
drive(s.handle(.start))
let rows = s.checklist.visibleRows(consents: s.consents)
let (main, group) = SetupAppScope.split(rows)
check(rows.count >= 18, "wiersze z prawdziwego silnika: \(rows.count)")
check(main.first?.id == .claude && main.contains { $0.id == .gmail } && !main.contains { $0.id == .calendar },
      "lista główna: claude…, gmail widoczny (zgoda), calendar nie")
check(group.map(\.id).contains(.repo) && group.map(\.id).contains(.app), "repo i app w grupie Done in Terminal")
check(s.checklist.row(.claude)?.state == .ok && s.checklist.row(.claudeLogin)?.state == .missing,
      "claude gotowy, claude-login brak (atrapa)")
let v = s.verdict
if case let .left(n) = v { check(n >= 2, "werdykt K-9: \(SetupCopy.thingsLeft(n))") } else { check(false, "werdykt: \(v)") }
check(s.checklist.verdict(consents: s.consents) != v, "werdykt okna ≠ werdykt całego silnika (bootstrap poza werdyktem)")

section("Show me first: plan na sucho, potem Run")
_ = s.handle(.showMeFirst(true))
let before = changes().count
drive(s.handle(.fix(.obsidian)))
check(s.phase == .preview(.obsidian), "fix obsidian → podgląd (faza \(s.phase))")
check(s.live?.commands.contains { $0.sh.contains("brew install --cask obsidian") && $0.dry } == true, "podgląd: polecenie z dry:true")
check(changes().count == before, "na sucho: zero zmian w atrapach")
drive(s.handle(.run(.obsidian)))
check(s.checklist.row(.obsidian)?.state == .ok, "po Run: Obsidian ok")
check(changes().contains { $0.contains("brew install --cask obsidian") }, "atrapa brew: CHANGE install --cask obsidian")

section("Installed: ledger --json, Undo… z planem")
let (olg, lg, _) = run(.ledger)
let lrows = SetupLedger.rows(lg)
check(exitOf(olg) == 0 && lrows.contains { $0.step == .obsidian && $0.canUndo }, "rejestr ma Obsidiana z poleceniem cofnięcia")
var u = SetupUndoRun()
if let r = lrows.first(where: { $0.step == .obsidian }) {
  let fx = u.begin(r)
  if case let .invoke(t, inv)? = fx.first {
    let (o, tr, _) = run(inv)
    _ = u.finished(token: t, exit: exitOf(o), events: tr.events)
  }
  if case let .confirm(_, cmds) = u.phase {
    check(cmds.contains { $0.contains("brew uninstall --cask obsidian") }, "Undo…: potwierdzenie pokazuje polecenie")
  } else { check(false, "Undo…: brak potwierdzenia (faza \(u.phase))") }
}
check(changes().filter { $0.contains("uninstall") }.isEmpty, "plan cofnięcia niczego nie odinstalował")

section("Krok w Terminalu: claude-login bez terminala → kod 10, plik .command (nieotwierany)")
_ = s.handle(.showMeFirst(false))
drive(s.handle(.fix(.claudeLogin)))
check(terminalSteps == [.claudeLogin], "efekt openTerminal(claude-login)")
check(s.terminalStep == .claudeLogin, "automat czeka na Terminal")
check(!changes().contains { $0.contains("auth login") }, "claude auth login nie uruchomione z aplikacji")
let events = appDir + "/claude-login.ndjson"
FileManager.default.createFile(atPath: events, contents: Data())
if let plan = try? TerminalHandoff.plan(step: .claudeLogin, engine: engine, eventsPath: events, environment: engEnv) {
  let f = appDir + "/fix-claude-login.command"
  try? Data(plan.commandFile.utf8).write(to: URL(fileURLWithPath: f))
  try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f)
  check(plan.commandLine.contains("MO_SETUP_SANDBOX_ONLY='1'") && plan.commandLine.contains("MO_SETUP_ROOT='/private/tmp/"),
        ".command niesie piaskownicę")
  check(plan.commandLine.hasSuffix("fix claude-login --events '\(events)'"), ".command: fix claude-login --events <plik>")
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/bash")
  p.arguments = ["-n", f]
  try? p.run()
  p.waitUntilExit()
  check(p.terminationStatus == 0, "bash -n na .command")
  let perm = (try? FileManager.default.attributesOfItem(atPath: f)[.posixPermissions] as? Int) ?? 0
  check(perm == 0o700, ".command z prawami 0700")
} else { check(false, "TerminalHandoff.plan") }
let undoPlan = try? TerminalHandoff.plan(step: .brew, engine: engine, eventsPath: events, environment: engEnv, command: .undo)
check(undoPlan?.commandLine.contains(" undo brew --events ") == true, "K-7: cofnięcie brew też przez .command")
drive(s.handle(.stop))
check(s.phase != .waiting(.claudeLogin, .terminal) && s.checklist.row(.claudeLogin) != nil, "Stop przy Terminalu → nowy check")

print("\n\(checks - fails) ok, \(fails) FAIL")
exit(fails == 0 ? 0 : 1)
