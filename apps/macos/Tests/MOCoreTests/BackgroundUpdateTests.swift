// Aktualizacja w tle: przełącznik, dekodery plików stanu skryptu, stan idle/preparing/ready/failed, polityka
// budowy (energia, bateria, raz na dobę, jedna naraz), pytanie o restart („Later” → następne uruchomienie albo 24 h),
// zdanie o agentach, teksty, `--kopia`, zgodność ze skryptem (wiersze i pola czytane z scripts/aktualizuj.sh).
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

private let a40 = "aaaaaaaaaaaa1b2c3d4e5f60718293a4b5c6d7e8"
private let b40 = "bbbbbbbbbbbb1b2c3d4e5f60718293a4b5c6d7e8"
private let hash64 = String(repeating: "c", count: 64)
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func data(_ s: String) -> Data { Data(s.utf8) }
private func available(_ target: String = b40) -> GitUpdateCheck {
  GitUpdateCheck(state: .available, installed: "aaaaaaaaaaaa", target: target, changes: 3)
}

@Suite struct BackgroundUpdateTests {
  // MARK: przełącznik

  @Test func przelacznikDomyslnieWlaczony() {
    #expect(BackgroundUpdateSettings.enabled(nil))
    #expect(BackgroundUpdateSettings.enabled(true))
    #expect(!BackgroundUpdateSettings.enabled(false))
    #expect(!BackgroundUpdateSettings.enabled(NSNumber(value: false)))
    #expect(BackgroundUpdateSettings.enabled("nie-wiem"))
  }

  // MARK: dekodery

  @Test func przygotowanieJsonZeSkryptu() {
    // dokładnie format zapisz_json z aktualizuj.sh (przebieg w piaskownicy)
    let r = PrepareRecord.decode(data("""
      {"status":"failed","class":"budowa","sentence":"The new version didn't build. Your current version is untouched.",\
      "log":"/x/a.log","from":"aaaaaaaaaaaa","target":"\(b40)","background":true,"at":"2026-11-17T10:00:00Z"}
      """))
    #expect(r?.status == .failed && r?.errorClass == "budowa" && r?.target == b40 && r?.background == true)
    #expect(r?.at == ISO8601DateFormatter().date(from: "2026-11-17T10:00:00Z"))
    let p = PrepareRecord.decode(data(#"{"status":"preparing","pid":4321,"target":"\#(b40)","at":"2026-11-17T10:00:00Z"}"#))
    #expect(p?.status == .preparing && p?.pid == 4321)
    #expect(PrepareRecord.decode(data(#"{"status":"cos"}"#)) == nil)
    #expect(PrepareRecord.decode(data("nie json")) == nil)
    #expect(PrepareRecord.decode(data(#"{"status":"ready","target":"nie-sha","pid":-3}"#))?.target == nil)
  }

  @Test func gotowaJson() {
    let m = PreparedMeta.decode(data(#"{"commit":"\#(b40)","from":"aaaaaaaaaaaa","changes":3,"hash":"\#(hash64)","identity":"X","pluginChanged":true,"at":"2026-11-17T10:00:00Z"}"#))
    #expect(m?.commit == b40 && m?.changes == 3 && m?.pluginChanged == true)
    #expect(PreparedMeta.decode(data(#"{"commit":"bbbbbbb","hash":"\#(hash64)"}"#)) == nil, "tylko pełne SHA")
    #expect(PreparedMeta.decode(data(#"{"commit":"\#(b40)"}"#)) == nil, "bez sumy")
  }

  // MARK: stan

  @Test func stanZDysku() {
    let alive: (Int32) -> Bool = { _ in true }, dead: (Int32) -> Bool = { _ in false }
    let preparing = PrepareRecord(status: .preparing, target: b40, pid: 99, at: t0)
    let meta = PreparedMeta(commit: b40, changes: 3, at: t0)
    #expect(BackgroundUpdateState.resolve(record: nil, meta: nil, installed: "aaaaaaaaaaaa", pidAlive: alive) == .idle)
    #expect(BackgroundUpdateState.resolve(record: preparing, meta: nil, installed: "aaaaaaaaaaaa", pidAlive: alive)
            == .preparing(target: b40, since: t0))
    #expect(BackgroundUpdateState.resolve(record: preparing, meta: nil, installed: "aaaaaaaaaaaa", pidAlive: dead) == .idle,
            "przerwana budowa (proces nie żyje) = idle, nie wieczne preparing")
    #expect(BackgroundUpdateState.resolve(record: nil, meta: meta, installed: "aaaaaaaaaaaa", pidAlive: alive)
            == .ready(target: b40, changes: 3, preparedAt: t0))
    #expect(BackgroundUpdateState.resolve(record: nil, meta: meta, installed: "bbbbbbbbbbbb-dirty", pidAlive: alive) == .idle,
            "gotowa wersja już zainstalowana")
    // budowa nowszej w toku przykrywa starszą gotową; porażka nowszej nie zabiera gotowej
    #expect(BackgroundUpdateState.resolve(record: preparing, meta: PreparedMeta(commit: a40), installed: "1234567", pidAlive: alive).isPreparing)
    let failed = PrepareRecord(status: .failed, target: b40, errorClass: "budowa", sentence: "x", log: "/l", at: t0)
    #expect(BackgroundUpdateState.resolve(record: failed, meta: PreparedMeta(commit: a40), installed: "1234567", pidAlive: alive).isReady)
    #expect(BackgroundUpdateState.resolve(record: failed, meta: nil, installed: "1234567", pidAlive: alive)
            == .failed(target: b40, errorClass: "budowa", sentence: "x", at: t0, log: "/l"))
    #expect(BackgroundUpdateState.resolve(record: failed, meta: nil, installed: "bbbbbbbbbbbb", pidAlive: alive) == .idle)
  }

  // MARK: polityka budowy

  @Test func budujeGdyJestNowaIWarunkiOk() {
    #expect(BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .idle, updaterBusy: false, power: .mains, now: t0)
            == .build(target: b40))
  }

  @Test func wylacznikINicNowego() {
    #expect(BackgroundBuildPolicy.decide(enabled: false, check: available(), state: .idle, updaterBusy: false, power: .mains, now: t0)
            == .skip(.disabled))
    for c in [nil, GitUpdateCheck(state: .upToDate), GitUpdateCheck(state: .offline), GitUpdateCheck(state: .available)] {
      #expect(BackgroundBuildPolicy.decide(enabled: true, check: c, state: .idle, updaterBusy: false, power: .mains, now: t0)
              == .skip(.nothingNew))
    }
  }

  @Test func jednaBudowaNaraz() {
    #expect(BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .preparing(target: a40, since: nil),
                                         updaterBusy: false, power: .mains, now: t0) == .skip(.alreadyPreparing))
    #expect(BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .idle, updaterBusy: true, power: .mains, now: t0)
            == .skip(.updaterBusy))
    #expect(BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .ready(target: b40, changes: 3, preparedAt: nil),
                                         updaterBusy: false, power: .mains, now: t0) == .skip(.alreadyReady))
    // gotowa starsza, a main poszedł dalej: budujemy nowszą (gotowa zostaje do czasu sukcesu)
    #expect(BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .ready(target: a40, changes: 1, preparedAt: nil),
                                         updaterBusy: false, power: .mains, now: t0) == .build(target: b40))
  }

  @Test func energiaIBateria() {
    func d(_ p: PowerState) -> BackgroundBuildDecision {
      BackgroundBuildPolicy.decide(enabled: true, check: available(), state: .idle, updaterBusy: false, power: p, now: t0)
    }
    #expect(d(PowerState(lowPowerMode: true)) == .skip(.lowPowerMode), "tryb oszczędzania energii także na zasilaczu")
    #expect(d(PowerState(onBattery: true, batteryPercent: 49)) == .skip(.onBattery(percent: 49)))
    #expect(d(PowerState(onBattery: true, batteryPercent: nil)) == .skip(.onBattery(percent: nil)))
    #expect(d(PowerState(onBattery: true, batteryPercent: 50)) == .build(target: b40))
    #expect(d(PowerState(onBattery: false, batteryPercent: 5)) == .build(target: b40), "na zasilaczu poziom bez znaczenia")
    #expect(BackgroundBuildPolicy.minBatteryPercent == 50)
  }

  @Test func porazkaNajwyzejRazNaDobe() {
    func d(_ cls: String, target: String = b40, now: Date) -> BackgroundBuildDecision {
      BackgroundBuildPolicy.decide(enabled: true, check: available(),
                                   state: .failed(target: target, errorClass: cls, sentence: nil, at: t0, log: nil),
                                   updaterBusy: false, power: .mains, now: now)
    }
    let doba = t0.addingTimeInterval(24 * 3600)
    #expect(d("budowa", now: t0.addingTimeInterval(6 * 3600)) == .skip(.failedRecently(until: doba)))
    #expect(d("weryfikacja", now: t0.addingTimeInterval(23 * 3600)) == .skip(.failedRecently(until: doba)))
    #expect(d("budowa", now: doba) == .build(target: b40), "po dobie znowu")
    #expect(d("budowa", target: a40, now: t0.addingTimeInterval(60)) == .skip(.failedRecently(until: doba)),
            "przegląd m2: main urósł, budowa padła — i tak najwyżej raz na dobę")
    #expect(d("budowa", target: a40, now: doba) == .build(target: b40))
    for cls in ["offline", "zajete", "miejsce", "anulowano"] {
      #expect(d(cls, now: t0.addingTimeInterval(60)) == .build(target: b40), "przejściowa: \(cls)")
    }
    #expect(d("budowa", now: t0.addingTimeInterval(-3600)) == .build(target: b40), "zegar cofnięty: nie blokujemy na zawsze")
  }

  // MARK: pytanie o restart

  @Test func pytanieORestart() {
    let launched = t0
    #expect(RestartPromptPolicy.shouldAsk(readyTarget: b40, later: nil, launchedAt: launched, now: t0))
    let later = RestartLater(target: b40, at: t0.addingTimeInterval(60))
    #expect(!RestartPromptPolicy.shouldAsk(readyTarget: b40, later: later, launchedAt: launched, now: t0.addingTimeInterval(3600)))
    #expect(RestartPromptPolicy.shouldAsk(readyTarget: b40, later: later, launchedAt: launched, now: t0.addingTimeInterval(60 + 24 * 3600)),
            "po 24 h")
    #expect(RestartPromptPolicy.shouldAsk(readyTarget: b40, later: later, launchedAt: t0.addingTimeInterval(7200), now: t0.addingTimeInterval(7300)),
            "następne uruchomienie aplikacji")
    #expect(RestartPromptPolicy.shouldAsk(readyTarget: a40, later: later, launchedAt: launched, now: t0.addingTimeInterval(3600)),
            "nowsza gotowa wersja: pytamy od razu")
    #expect(RestartPromptPolicy.reminderDate(after: later) == t0.addingTimeInterval(60 + 24 * 3600))
    let enc = try? JSONEncoder().encode(later)
    #expect(enc.flatMap { try? JSONDecoder().decode(RestartLater.self, from: $0) } == later)
  }

  // MARK: agenci

  @Test func zdanieOAgentach() {
    typealias C = BackgroundUpdateCopy
    #expect(C.agentsSentence(RestartImpact(working: 0, waiting: 0, tasks: 0)) == nil)
    #expect(C.agentsSentence(RestartImpact(working: 1, waiting: 0, tasks: 0))
            == "1 agent is working: it keeps running in its terminal.")
    #expect(C.agentsSentence(RestartImpact(working: 3, waiting: 1, tasks: 0))
            == "3 agents are working and 1 is waiting for you: they keep running in their terminals, and the question moves back to the terminal.")
    #expect(C.agentsSentence(RestartImpact(working: 0, waiting: 2, tasks: 0))
            == "2 agents are waiting for you: they keep running in their terminals, and the questions move back to the terminal.")
    #expect(C.agentsSentence(RestartImpact(working: 2, waiting: 0, tasks: 1))
            == "2 agents are working: they keep running in their terminals. 1 background task stops.")
    #expect(C.agentsSentence(RestartImpact(working: 0, waiting: 0, tasks: 3)) == "3 background tasks stop.")
    #expect(RestartImpact(working: -2, waiting: -1, tasks: -5) == RestartImpact(working: 0, waiting: 0, tasks: 0))
  }

  // MARK: teksty

  @Test func teksty() {
    typealias C = BackgroundUpdateCopy
    #expect(C.restartMenuTitle(changes: 12) == "Restart to update · 12 changes")
    #expect(C.restartMenuTitle(changes: 1) == "Restart to update · 1 change")
    #expect(C.restartMenuTitle(changes: nil) == "Restart to update")
    #expect(C.updatedLine(changes: 12) == "modularOS updated · 12 changes")
    #expect(C.updatedLine(changes: 0) == "modularOS updated")
    #expect(C.failedMenuTitle == "Couldn't prepare the update · Details")
    #expect(C.toggleTitle == "Prepare updates in the background")
    #expect(C.restartNow == "Restart now" && C.later == "Later")
    let utc = TimeZone(identifier: "UTC")!
    #expect(C.goBackDetail(commit: "7e3a9c15d2b4", date: ISO8601DateFormatter().date(from: "2026-11-16T15:32:00Z"), timeZone: utc)
            == "Version 7e3a9c1 from Nov 16, 15:32")
    #expect(C.goBackDetail(commit: "7e3a9c15d2b4", date: nil) == "Version 7e3a9c1")
    // jedna linia samoczynna widgetu: krótka
    #expect(C.updatedLine(changes: 999).count <= 40)
  }

  // MARK: --kopia

  @Test func kopia() {
    let r = RestoreCandidate.parse("@@ kopia 7e3a9c15d2b4 2026-11-16T15:32:00Z /Users/x/modularOS-kopie/moduleONE-20261116-153200.app\n")
    #expect(r?.commit == "7e3a9c15d2b4" && r?.path == "/Users/x/modularOS-kopie/moduleONE-20261116-153200.app")
    #expect(r?.date == ISO8601DateFormatter().date(from: "2026-11-16T15:32:00Z"))
    #expect(RestoreCandidate.parse("@@ kopia brak\n") == nil)
    #expect(RestoreCandidate.parse("@@ kopia 7e3a9c15d2b4 - /a b/moduleONE-1.app")?.date == nil)
    #expect(RestoreCandidate.parse("@@ kopia 7e3a9c15d2b4 - /a b/moduleONE-1.app")?.path == "/a b/moduleONE-1.app")
  }

  // MARK: zgodność ze skryptem

  @Test func skryptNiesiePolaIWiersze() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("scripts/aktualizuj.sh"), encoding: .utf8)
    for needle in ["\"status=preparing\" \"pid=#$$\"", "\"status=ready\"", "\"status=failed\" \"class=$klasa\"",
                   "\"commit=$CEL_SHA\"", "\"hash=$suma\"", "znacznik koniec przygotowana", "znacznik kopia brak",
                   "etap odkladam", "/usr/sbin/taskpolicy -b /usr/bin/nice -n 15", "przygotowanie.json", "$STAN/gotowa\""] {
      #expect(src.contains(needle), "aktualizuj.sh: \(needle)")
    }
    #expect(GitUpdateStage(rawValue: "odkladam") == .storing)
    for cls in BackgroundBuildPolicy.transientClasses {
      #expect(src.contains("    \(cls)) echo"), "klasa \(cls) w zdanie()")
    }
    let s = GitUpdatePaths.stateDir(home: "/Users/x")
    #expect(GitUpdatePaths.prepareRecord(s).hasSuffix("/update/przygotowanie.json"))
    #expect(GitUpdatePaths.preparedMeta(s).hasSuffix("/update/gotowa/gotowa.json"))
  }

  // MARK: kontrole gotowej paczki

  @Test func gotowaTylkoPotwierdzona() {
    let r = BackgroundUpdateState.ready(target: b40, changes: 3, preparedAt: t0)
    #expect(BackgroundUpdateState.gated(r, verifiedTarget: nil) == .idle, "M1: sam gotowa.json nie daje pytania")
    #expect(BackgroundUpdateState.gated(r, verifiedTarget: a40) == .idle)
    #expect(BackgroundUpdateState.gated(r, verifiedTarget: b40) == r)
    #expect(BackgroundUpdateState.gated(.preparing(target: b40, since: nil), verifiedTarget: nil).isPreparing)
    #expect(PreparedCheck.parse("@@ gotowa ok \(b40)\n") == b40)
    #expect(PreparedCheck.parse("@@ gotowa zla suma drzewa niezgodna z gotowa.json\n") == nil)
    #expect(PreparedCheck.parse("@@ gotowa ok bbbbbbb\n") == nil, "tylko pełne SHA")
    #expect(PreparedCheck.parse("") == nil)
  }

  @Test func pidPonownieUzyty() {
    #expect(PreparedCheck.preparingAlive(pid: 42, lockPid: "42\n", command: "/bin/bash /x/update/aktualizuj.sh --przygotuj --w-tle"))
    #expect(!PreparedCheck.preparingAlive(pid: 42, lockPid: nil, command: "/bin/bash /x/aktualizuj.sh"), "bez blokady")
    #expect(!PreparedCheck.preparingAlive(pid: 42, lockPid: "77", command: "/bin/bash /x/aktualizuj.sh"), "blokada innego")
    #expect(!PreparedCheck.preparingAlive(pid: 42, lockPid: "42", command: "/Applications/Safari.app/Contents/MacOS/Safari"),
            "PID ponownie użyty przez inny proces")
  }

  @Test func jednaUdanaBudowaNaDobeGdyGotowaCzeka() {
    let check = GitUpdateCheck(state: .available, installed: "1234567", target: b40, changes: 3)
    func d(preparedAt: Date?, now: Date) -> BackgroundBuildDecision {
      BackgroundBuildPolicy.decide(enabled: true, check: check, state: .ready(target: a40, changes: 1, preparedAt: preparedAt),
                                   updaterBusy: false, power: .mains, now: now)
    }
    #expect(d(preparedAt: t0, now: t0.addingTimeInterval(6 * 3600)) == .skip(.readyWaiting(until: t0.addingTimeInterval(24 * 3600))))
    #expect(d(preparedAt: t0, now: t0.addingTimeInterval(24 * 3600)) == .build(target: b40))
    #expect(d(preparedAt: nil, now: t0) == .build(target: b40))
  }

  @Test func restartZPowiadomieniaPrzeliczaStan() {
    let sent = RestartImpact(working: 2, waiting: 0, tasks: 0)
    #expect(RestartPromptPolicy.notificationRestart(sent: sent, now: RestartImpact(working: 3, waiting: 0, tasks: 0)) == .restart,
            "agenci w terminalach przeżywają — więcej pracujących nie zmienia zgody")
    #expect(RestartPromptPolicy.notificationRestart(sent: sent, now: RestartImpact(working: 0, waiting: 0, tasks: 0)) == .restart)
    #expect(RestartPromptPolicy.notificationRestart(sent: sent, now: RestartImpact(working: 2, waiting: 0, tasks: 1)) == .ask,
            "M2: zadanie usługi zostałoby przerwane")
    #expect(RestartPromptPolicy.notificationRestart(sent: sent, now: RestartImpact(working: 2, waiting: 1, tasks: 0)) == .ask)
    #expect(RestartPromptPolicy.notificationRestart(sent: RestartImpact(working: 0, waiting: 0, tasks: 1),
                                                    now: RestartImpact(working: 0, waiting: 0, tasks: 1)) == .ask,
            "n2: ta sama liczba, ale inne zadanie — przy jakimkolwiek zadaniu okno")
    #expect(RestartPromptPolicy.notificationRestart(sent: RestartImpact(working: 0, waiting: 2, tasks: 0),
                                                    now: RestartImpact(working: 0, waiting: 1, tasks: 0)) == .ask,
            "n2: mniej czekających, ale wciąż ktoś czeka")
    #expect(RestartPromptPolicy.notificationRestart(sent: nil, now: RestartImpact(working: 0, waiting: 0, tasks: 0)) == .ask,
            "powiadomienie z poprzedniego uruchomienia: nie wiemy, co mówiło")
  }

  /// Build z innego repo: śledzone repo ma inną historię i starszy main.
  @Test func buildDeweloperski() {
    let wHistorii = GitUpdateCheck(state: .available, installed: "1234567", target: b40, changes: 3)
    let aktualna = GitUpdateCheck(state: .upToDate, installed: "1234567")
    let obca = GitUpdateCheck.parse("@@ zainstalowana dddddddddddd\n@@ main \(b40)\n@@ stan obca\n")
    #expect(obca.state == .devBuild && obca.errorClass == nil)
    #expect(UpdateTrack.status(wHistorii) == .tracked && UpdateTrack.status(aktualna) == .tracked)
    #expect(UpdateTrack.status(obca) == .devBuild, "commit spoza historii → wyłączone")
    #expect(UpdateTrack.status(nil) == .unknown, "brak stanu → bez budowy")
    #expect(UpdateTrack.status(GitUpdateCheck(state: .offline)) == .unknown, "bez sieci → bez budowy")
    func d(_ c: GitUpdateCheck?) -> BackgroundBuildDecision {
      BackgroundBuildPolicy.decide(enabled: true, check: c, state: .idle, updaterBusy: false, power: .mains, now: t0)
    }
    #expect(d(wHistorii) == .build(target: b40))
    #expect(d(obca) == .skip(.devBuild))
    #expect(d(nil) == .skip(.nothingNew) && d(GitUpdateCheck(state: .offline)) == .skip(.nothingNew))
    // gotowa wersja z wcześniej (np. sprzed instalacji builda deweloperskiego) nie daje pytania ani „Restart to update”
    let r = BackgroundUpdateState.ready(target: b40, changes: 3, preparedAt: t0)
    #expect(GitMenuUpdate.make(enabled: true, background: true, state: r, check: obca) == .devBuild)
    #expect(GitMenuUpdate.make(enabled: true, background: false, state: .idle, check: obca) == .devBuild)
    let menu = StatusMenuLayout.entries(StatusMenuInput(update: StatusMenuUpdate.from(.devBuild)))
    #expect(menu.contains(.hint("This is a development build. Updates are off.")) && StatusMenuLayout.flat(menu).contains(.checkUpdates))
    let about = AboutUpdatePane.make(enabled: true, background: true, state: r, check: obca, checking: false, lastCheck: t0,
                                     restore: nil, now: t0)
    #expect(about.title == "Development build" && about.detail == UpdateTrack.devBuildSentence && about.button == .checkNow)
    #expect(GitUpdateCopy.sentence(errorClass: "obca") == UpdateTrack.devBuildSentence)
  }

  @Test func skryptPrzegladu() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("scripts/aktualizuj.sh"), encoding: .utf8)
    #expect(src.contains("potwierdzenie) echo \"Couldn't confirm this version with GitHub. Try again when you're online.\""))
    #expect(src.contains("copy before the swap") && src.contains("-przed-powrotem"))
    #expect(!src.contains("niczego z nich\n# nie bierze na wiarę"), "uczciwy komentarz (m6)")
    #expect(GitUpdateCopy.sentence(errorClass: "potwierdzenie") == "Couldn't confirm this version with GitHub. Try again when you're online.")
  }
}
