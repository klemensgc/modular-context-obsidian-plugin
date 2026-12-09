// Aktualizacje: dekodery wyniku `scripts/aktualizuj.sh` (wiersze „@@”, `ostatnia.json`), bramka drogi z gita,
// harmonogram, teksty menu i okna oraz zgodność zdań o błędach z funkcją `zdanie()` skryptu (test czyta skrypt z repo).
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent().deletingLastPathComponent()

private let main40 = "1f2e3d4c5b6a8a1b2c3d4e5f60718293a4b5c6d7"

@Suite struct GitUpdateTests {
  // MARK: --sprawdz

  @Test func sprawdzAktualna() {
    let c = GitUpdateCheck.parse("""
      @@ repo klemensgc/modular-os
      @@ zainstalowana 1f2e3d4c5b6a
      @@ main \(main40)
      @@ stan aktualna
      """)
    #expect(c.state == .upToDate && c.installed == "1f2e3d4c5b6a" && c.target == main40)
    #expect(c.errorClass == nil && c.sentence == nil)
  }

  @Test func sprawdzDostepna() {
    var out = "@@ repo klemensgc/modular-os\n@@ zainstalowana 9a8b7c6d5e4f\n@@ main \(main40)\n@@ stan dostepna\n"
    out += "@@ zmian 23\n@@ pierwsza tak\n  zwykły wiersz dla człowieka\n"
    for i in 0..<25 { out += "@@ zmiana abc12\(String(format: "%02d", i)) Zmiana numer \(i)\n" }
    let c = GitUpdateCheck.parse(out)
    #expect(c.state == .available)
    #expect(c.changes == 23 && c.firstBuild && c.installed == "9a8b7c6d5e4f" && c.target == main40)
    #expect(c.titles.count == 20, "najwyżej 20 tytułów")
    #expect(c.titles.first == "abc1200 Zmiana numer 0")
    #expect(GitUpdateLine.splitFirst(c.titles[0]) == ("abc1200", "Zmiana numer 0"))
  }

  @Test func sprawdzDostepnaBezLiczby() {
    // na sucho albo zainstalowany commit spoza historii main: „@@ zmian ?”
    let c = GitUpdateCheck.parse("@@ zainstalowana 9a8b7c6\n@@ main \(main40)\n@@ stan dostepna\n@@ zmian ?\n")
    #expect(c.state == .available && c.changes == nil && !c.firstBuild)
    #expect(GitUpdateCopy.menuTitle(changes: c.changes) == "Update modularOS…")
  }

  @Test func sprawdzDostepnaBezMainToBlad() {
    let c = GitUpdateCheck.parse("@@ zainstalowana 9a8b7c6\n@@ stan dostepna\n@@ zmian 3\n")
    #expect(c.state == .failed && c.errorClass == "inny")
  }

  @Test func sprawdzOfflineZajeteBlad() {
    let off = GitUpdateCheck.parse("@@ zainstalowana 9a8b7c6\n@@ stan offline\n")
    #expect(off.state == .offline && off.errorClass == "offline")
    #expect(GitUpdateCheck.parse("@@ stan zajete\n").state == .busy)
    let b = GitUpdateCheck.parse("@@ stan blad\n@@ blad dostep GitHub didn't let this Mac read the modularOS code.\n")
    #expect(b.state == .failed && b.errorClass == "dostep" && b.sentence == "GitHub didn't let this Mac read the modularOS code.")
    let bezZdania = GitUpdateCheck.parse("@@ stan blad\n@@ blad klon-obcy\n")
    #expect(bezZdania.errorClass == "klon-obcy" && bezZdania.sentence == nil)
  }

  @Test func sprawdzUcietyAlboPusty() {
    #expect(GitUpdateCheck.parse("").state == .failed)
    #expect(GitUpdateCheck.parse("", exitCode: 2).errorClass == "kod-2")
    #expect(GitUpdateCheck.parse("@@ zainstalowana 9a8b7c6\nbash: coś\n").errorClass == "inny")
    #expect(GitUpdateCheck.parse("@@ stan nieznany\n").state == .failed)
  }

  @Test func sprawdzOdrzucaSmieci() {
    let c = GitUpdateCheck.parse("@@ zainstalowana NIE-SHA\n@@ main krotkie\n@@ stan aktualna\n@@ zmiana bez-sha tytuł\n")
    #expect(c.installed == nil && c.target == nil && c.titles.isEmpty)
    let z = GitUpdateCheck.parse("@@ main \(main40)\n@@ stan dostepna\n@@ zmian -4\n@@ zmiana abc1234 \u{1b}[31mKolor\u{1b}[0m\n")
    #expect(z.changes == nil && z.titles == ["abc1234 Kolor"])
  }

  // MARK: postęp --aktualizuj

  @Test func postepEtapyIZamkniecie() {
    var p = GitUpdateProgress()
    #expect(p.stage == nil && !p.done)
    for l in ["modularOS update · 2026-11-16", "", "== 1. Aplikacja i podpis", "@@ etap sprawdzam", "@@ zainstalowana 9a8b7c6",
              "@@ etap pobieram", "@@ cel 1f2e3d4c5b6a", "@@ zmian 4", "@@ etap buduje", "\u{1b}[1m==> budowa\u{1b}[0m",
              "@@ etap weryfikuje", "@@ etap zamykam", "@@ zamknij"] {
      p.consume(l)
    }
    #expect(p.stage == .closing && p.quitRequested && p.target == "1f2e3d4c5b6a" && p.changes == 4)
    #expect(!p.lines.contains { $0.hasPrefix("@@") }, "wiersze maszynowe nie trafiają do widoku")
    #expect(!p.lines.contains(""), "puste wiersze pominięte")
    #expect(p.lines.contains("==> budowa"), "bez ANSI")
    p.consume("@@ etap podmieniam"); p.consume("@@ etap uruchamiam"); p.consume("@@ koniec gotowe 1f2e3d4c5b6a 4")
    #expect(p.finished == "gotowe" && p.done && !p.failed)
  }

  @Test func postepBlad() {
    var p = GitUpdateProgress()
    p.consume("@@ etap buduje")
    p.consume("@@ blad budowa The new version didn't build. Your current version is untouched.")
    #expect(p.failed && p.done && p.errorClass == "budowa")
    #expect(p.sentence == "The new version didn't build. Your current version is untouched.")
  }

  @Test func postepLimitWierszy() {
    var p = GitUpdateProgress()
    for i in 0..<(GitUpdateProgress.maxLines + 50) { p.consume("wiersz \(i)") }
    #expect(p.lines.count == GitUpdateProgress.maxLines && p.lines.last == "wiersz \(GitUpdateProgress.maxLines + 49)")
  }

  @Test func postepWtyczki() {
    var p = GitUpdateProgress()
    "  vault: /x\n  kopia zapasowa: /k\n@@ kopia /k\n@@ koniec gotowe\n".split(separator: "\n").forEach { p.consume(String($0)) }
    #expect(p.finished == "gotowe")
    var q = GitUpdateProgress()
    q.consume("@@ blad vault No vault is set up for modularOS yet (Get started… in the menu bar, then More › Obsidian).")
    #expect(q.errorClass == "vault")
  }

  // MARK: ostatnia.json

  @Test func wynikOk() throws {
    // format zapisz_wynik z aktualizuj.sh
    let j = #"{"status":"ok","from":"9a8b7c6d5e4f","to":"1f2e3d4c5b6a","changes":4,"log":"/x/przebieg.log","pluginChanged":true,"vault":"/Users/a/vault","googleAccounts":1,"at":"2026-01-01T00:00:00Z"}"#
    let o = try #require(GitUpdateOutcome.decode(Data(j.utf8)))
    #expect(o.ok && o.from == "9a8b7c6d5e4f" && o.to == "1f2e3d4c5b6a" && o.changes == 4 && o.log == "/x/przebieg.log")
    #expect(o.pluginChanged && o.vault == "/Users/a/vault" && o.googleAccounts == 1 && o.offersPlugin)
    #expect(GitUpdateCopy.doneSentence(to: o.to, changes: o.changes) == "Updated to 1f2e3d4 · 4 changes.")
  }

  @Test func wynikOkBezWtyczki() throws {
    let j = #"{"status":"ok","from":"a","to":"1f2e3d4c5b6a","changes":null,"log":"","pluginChanged":false,"vault":"","googleAccounts":0}"#
    let o = try #require(GitUpdateOutcome.decode(Data(j.utf8)))
    #expect(o.changes == nil && o.log == nil && o.vault == nil && !o.offersPlugin)
    #expect(GitUpdateCopy.doneSentence(to: o.to, changes: o.changes) == "Updated to 1f2e3d4.")
    #expect(GitUpdateCopy.doneSentence(to: o.to, changes: 1) == "Updated to 1f2e3d4 · 1 change.")
    // zmieniona wtyczka, ale bez vaulta w konfiguracji: bez propozycji
    let bez = #"{"status":"ok","to":"1f2e3d4","pluginChanged":true,"vault":""}"#
    #expect(GitUpdateOutcome.decode(Data(bez.utf8))?.offersPlugin == false)
  }

  @Test func wynikBlad() throws {
    let j = #"{"status":"failed","class":"start","sentence":"The new version didn't start, so the previous version was put back.","log":"/x/a.log","from":"9a8b7c6","to":"1f2e3d4c5b6a","appClosed":true}"#
    let o = try #require(GitUpdateOutcome.decode(Data(j.utf8)))
    #expect(!o.ok && o.errorClass == "start" && o.appClosed && o.log == "/x/a.log" && !o.offersPlugin)
    #expect(o.sentence == GitUpdateCopy.sentence(errorClass: "start"))
  }

  @Test func wynikZlyPlik() {
    #expect(GitUpdateOutcome.decode(Data("nie json".utf8)) == nil)
    #expect(GitUpdateOutcome.decode(Data(#"{"status":"cos"}"#.utf8)) == nil)
    #expect(GitUpdateOutcome.decode(Data(#"[1]"#.utf8)) == nil)
    // liczba podana jako bool / ujemna — odrzucona
    let o = GitUpdateOutcome.decode(Data(#"{"status":"ok","changes":true,"googleAccounts":-1,"pluginChanged":1}"#.utf8))
    #expect(o?.changes == nil && o?.googleAccounts == nil && o?.pluginChanged == false)
  }

  // MARK: bramka, harmonogram, ścieżki

  @Test func bramka() {
    #expect(GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: "1f2e3d4c5b6a", inApplications: true))
    #expect(GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: "1f2e3d4-dirty", inApplications: true))
    #expect(!GitUpdateGate.enabled(sparkleStarted: true, scriptPresent: true, buildCommit: "1f2e3d4", inApplications: true),
            "Sparkle działa (Developer ID): ta droga się wyłącza")
    #expect(!GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: false, buildCommit: "1f2e3d4", inApplications: true))
    #expect(!GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: nil, inApplications: true))
    #expect(!GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: "unknown", inApplications: true))
    #expect(!GitUpdateGate.enabled(sparkleStarted: false, scriptPresent: true, buildCommit: "1f2e3d4", inApplications: false))
    #expect(GitUpdateGate.commit(" 1f2e3d4-dirty\n") == "1f2e3d4")
    #expect(GitUpdateGate.bundledScript == "update/aktualizuj.sh")
  }

  @Test func harmonogram() {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(GitUpdateSchedule.isDue(lastCheck: nil, now: t))
    #expect(!GitUpdateSchedule.isDue(lastCheck: t, now: t.addingTimeInterval(5 * 3600)))
    #expect(GitUpdateSchedule.isDue(lastCheck: t, now: t.addingTimeInterval(6 * 3600)))
    #expect(GitUpdateSchedule.isDue(lastCheck: t, now: t.addingTimeInterval(-60)), "zegar cofnięty")
    #expect(GitUpdateSchedule.firstDelay == 60 && GitUpdateSchedule.interval == 6 * 3600)
  }

  @Test func sciezki() {
    let s = GitUpdatePaths.stateDir(home: "/Users/a")
    #expect(s == "/Users/a/Library/Application Support/modularOS/update")
    #expect(GitUpdatePaths.outcome(s).hasSuffix("/update/ostatnia.json"))
    #expect(GitUpdatePaths.cancel(s).hasSuffix("/update/anuluj"))
    #expect(GitUpdatePaths.scriptCopy(s).hasSuffix("/update/aktualizuj.sh"))
    let l = GitUpdatePaths.log(home: "/Users/a", at: Date(timeIntervalSince1970: 0))
    #expect(l.hasPrefix("/Users/a/Library/Logs/modular-context/aktualizacja-") && l.hasSuffix(".log"))
  }

  @Test func piaskownicaTylkoWTmp() {
    let ok = ["MO_UPDATE_SANDBOX_ONLY": "1", "HOME": "/private/tmp/sb/home", "MO_UPDATE_HOME": "/private/tmp/sb/stan",
              "MO_UPDATE_APPS_DIR": "/private/tmp/sb/apps"]
    let r = GitUpdatePaths.resolve(process: ok, home: "/Users/a")
    #expect(r.sandbox && r.home == "/private/tmp/sb/home" && r.state == "/private/tmp/sb/stan")
    var zle = ok; zle["MO_UPDATE_HOME"] = "/Users/a/stan"
    let z = GitUpdatePaths.resolve(process: zle, home: "/Users/a")
    #expect(!z.sandbox && z.home == "/Users/a" && z.state == GitUpdatePaths.stateDir(home: "/Users/a"))
    #expect(!GitUpdatePaths.resolve(process: ["HOME": "/private/tmp/x"], home: "/Users/a").sandbox)
  }

  // MARK: środowisko aktualizatora (16.11: aplikacja z `env -i` ma PATH=/usr/bin:/bin…)

  @Test func envPelnyPathBezAgentow() {
    let proc = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/Users/a", "USER": "a", "CLAUDECODE": "1",
                "MO_UPDATE_HOME": "/private/tmp/x"]
    let login = ["PATH": "/Users/a/.nvm/bin:/usr/bin:/bin", "LANG": "pl_PL.UTF-8", "CLAUDE_CODE_ENTRYPOINT": "cli",
                 "CODEX_SANDBOX": "seatbelt", "MC_AGENT_ID": "x", "ANTHROPIC_BASE_URL": "https://p"]
    let e = GitUpdateEnv.make(login: login, process: proc, home: "/Users/a")
    let path = e["PATH"]!.split(separator: ":").map(String.init)
    #expect(path.first == "/Users/a/.nvm/bin")
    for d in ["/opt/homebrew/bin", "/usr/local/bin", "/Users/a/.local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
      #expect(path.contains(d), "PATH bez \(d)")
    }
    #expect(Set(path).count == path.count)
    #expect(e["HOME"] == "/Users/a" && e["USER"] == "a" && e["LANG"] == "pl_PL.UTF-8" && e["ANTHROPIC_BASE_URL"] == "https://p")
    for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CODEX_SANDBOX", "MC_AGENT_ID", "MO_UPDATE_HOME"] { #expect(e[k] == nil, "\(k)") }
  }

  @Test func envBezSondyPowlokiIPiaskownica() {
    let proc = ["PATH": "/usr/bin:/bin", "HOME": "/Users/b", "MO_UPDATE_SANDBOX_ONLY": "1", "MO_UPDATE_HOME": "/private/tmp/s",
                "MO_KOPIE": "/private/tmp/k", "CLAUDECODE": "1"]
    let e = GitUpdateEnv.make(login: nil, process: proc, home: "/Users/b")
    #expect(e["PATH"]!.hasPrefix("/opt/homebrew/bin:"))
    #expect(e["MO_UPDATE_HOME"] == "/private/tmp/s" && e["MO_KOPIE"] == "/private/tmp/k" && e["MO_UPDATE_SANDBOX_ONLY"] == "1")
    #expect(e["CLAUDECODE"] == nil)
    #expect(GitUpdateEnv.make(login: [:], process: [:], home: "/Users/c")["HOME"] == "/Users/c")
  }

  // MARK: czytelna wersja

  @Test func etykietaWersji() {
    #expect(BuildVersionLabel.text(bundleVersion: "1.0.0.203003141100", shortVersion: "1.0.0-beta.1",
                                   commit: "2c3b4a5aaaaa", timeZone: TimeZone(identifier: "Europe/Warsaw")!)
            == "Version 2030-03-14 12:00 · 2c3b4a5")
    #expect(BuildVersionLabel.text(bundleVersion: "1.0.0.1", shortVersion: "1.0.0-beta.1",
                                   commit: "4d5e6f708192") == "Version 1.0.0-beta.1 (1.0.0.1) · 4d5e6f7")
    #expect(BuildVersionLabel.text(bundleVersion: nil, shortVersion: nil, commit: "abcdef1234-dirty") == "Version abcdef1-dirty")
    #expect(BuildVersionLabel.text(bundleVersion: nil, shortVersion: nil, commit: nil) == nil)
  }

  @Test func szacunekCzasu() {
    #expect(GitUpdateCopy.remaining(elapsed: 10, firstBuild: false, stage: .fetching) == "About 5 minutes left (under a minute so far).")
    #expect(GitUpdateCopy.remaining(elapsed: 125, firstBuild: true, stage: .building) == "About 8 minutes left (2 minutes so far).")
    #expect(GitUpdateCopy.remaining(elapsed: 400, firstBuild: false, stage: .building).hasPrefix("A minute or two left"))
    #expect(GitUpdateCopy.remaining(elapsed: 70, firstBuild: false, stage: .swapping) == "Almost done (1 minute so far).")
    #expect(GitUpdateCopy.exitedEarly(code: 127).contains("exit code 127"))
    #expect(GitUpdateCopy.sentence(errorClass: "narzedzia").contains(HubCopy.menuItem + " in the menu bar"))
  }

  // MARK: kanał aktualizacji

  @Test func kanalZGalezia() {
    let c = GitUpdateCheck.parse("""
      @@ repo demo/kandydat
      @@ galaz rc
      @@ zainstalowana 1f2e3d4c5b6a
      @@ main \(main40)
      @@ stan dostepna
      @@ zmian 2
      """)
    #expect(c.state == .available && c.branch == "rc" && c.target == main40)
    #expect(GitUpdateCopy.confirmLead(changes: c.changes, installed: c.installed, branch: c.branch)
      == "2 changes on rc since your version. Your version is 1f2e3d4.")
    #expect(GitUpdateCopy.upToDate("1f2e3d4c5b6a", branch: "rc") == "Your version (1f2e3d4) is the newest on rc.")
  }

  @Test func kanalBezWierszaGaleziToMain() {
    let c = GitUpdateCheck.parse("@@ repo klemensgc/modular-os\n@@ zainstalowana 1f2e3d4c5b6a\n@@ main \(main40)\n@@ stan aktualna\n")
    #expect(c.branch == nil)
    #expect(GitUpdateCopy.upToDate(c.installed, branch: c.branch) == "Your version (1f2e3d4) is the newest on main.")
    for zla in ["-x", "/x", "a..b", "a b", ""] {
      #expect(GitUpdateCheck.parse("@@ galaz \(zla)\n@@ stan aktualna\n").branch == nil, "gałąź \(zla)")
    }
  }

  // MARK: teksty

  @Test func tekstyMenuIOkna() {
    #expect(GitUpdateCopy.menuTitle(changes: 3) == "Update modularOS… · 3 changes")
    #expect(GitUpdateCopy.menuTitle(changes: 1) == "Update modularOS… · 1 change")
    #expect(GitUpdateCopy.confirmLead(changes: 3, installed: "9a8b7c6d5e4f") == "3 changes on main since your version. Your version is 9a8b7c6.")
    #expect(GitUpdateCopy.confirmLead(changes: nil, installed: nil) == "A newer version is on main.")
    #expect(GitUpdateCopy.timeEstimate(firstBuild: true).contains("10 minutes"))
    #expect(GitUpdateCopy.timeEstimate(firstBuild: false) == "Takes about 3–5 minutes.")
    #expect(GitUpdateCopy.upToDate("1f2e3d4c5b6a") == "Your version (1f2e3d4) is the newest on main.")
    #expect(GitUpdateCopy.updatePlugin == "Update the Obsidian plugin too")
    #expect(GitUpdateCopy.updateAndRestart == "Update and Restart")
    for s in GitUpdateStage.allCases { #expect(!GitUpdateCopy.stageText(s).isEmpty) }
    #expect(GitUpdateCopy.saysCurrentIsSafe(GitUpdateCopy.sentence(errorClass: "budowa")))
    #expect(GitUpdateCopy.saysCurrentIsSafe(GitUpdateCopy.sentence(errorClass: "start")))
    #expect(!GitUpdateCopy.saysCurrentIsSafe(GitUpdateCopy.sentence(errorClass: "nie-zamknieta")))
    #expect(!GitUpdateCopy.saysCurrentIsSafe(GitUpdateCopy.sentence(errorClass: "offline")))
    #expect(GitUpdateCopy.saysCurrentIsSafe(GitUpdateCopy.sentence(errorClass: "zawieszona")))
    #expect(GitUpdateCopy.sentence(errorClass: "zawieszona") == "The update stopped responding and was cancelled. Your current version is untouched.")
    #expect(GitUpdateCopy.sentence(errorClass: "zajete") == "An update is already in progress. Wait for it to finish.")
  }

  /// A quit requested by the updater never asks about work in progress (an unanswered alert kept the app running
  /// until the script gave up); a plain quit with the app's own daemon running still asks.
  @Test func zamkniecieNaProsbeAktualizatora() {
    #expect(!UpdateQuitPolicy.asksAboutBusyWork(updaterQuitting: true, skipRequested: false, daemonRunning: true))
    #expect(!UpdateQuitPolicy.asksAboutBusyWork(updaterQuitting: true, skipRequested: true, daemonRunning: true))
    #expect(!UpdateQuitPolicy.asksAboutBusyWork(updaterQuitting: false, skipRequested: true, daemonRunning: true))
    #expect(!UpdateQuitPolicy.asksAboutBusyWork(updaterQuitting: false, skipRequested: false, daemonRunning: false))
    #expect(UpdateQuitPolicy.asksAboutBusyWork(updaterQuitting: false, skipRequested: false, daemonRunning: true))
    // The app gives up on the normal path well before the script's osascript request (30 s) and its limit (120 s).
    #expect(UpdateQuitPolicy.forceExitAfter < 30)
  }

  /// Zdania o błędach w aplikacji = `zdanie()` w scripts/aktualizuj.sh (skrypt zwykle przysyła swoje; aplikacja ma
  /// zapas na wypadek uciętego wiersza).
  @Test func zdaniaZgodneZeSkryptem() throws {
    let src = try String(contentsOf: repo.appendingPathComponent("scripts/aktualizuj.sh"), encoding: .utf8)
    guard let start = src.range(of: "zdanie() {"), let end = src.range(of: "\n}\n", range: start.upperBound..<src.endIndex) else {
      Issue.record("brak zdanie() w aktualizuj.sh"); return
    }
    var pary = 0
    for line in src[start.upperBound..<end.lowerBound].split(separator: "\n") {
      let l = line.trimmingCharacters(in: .whitespaces)
      guard let paren = l.firstIndex(of: ")"), let q1 = l.firstIndex(of: "\""), let q2 = l.lastIndex(of: "\""), q1 < q2 else { continue }
      let cls = String(l[..<paren])
      let text = String(l[l.index(after: q1)..<q2])
      #expect(GitUpdateCopy.sentence(errorClass: cls == "*" ? "cos-innego" : cls) == text, "klasa \(cls)")
      pary += 1
    }
    #expect(pary >= 12)
  }

  /// Klik w „⌘↵ restart now” w linii klawiszy: to samo co klik w wiersz (pierwszy stawia fokus, drugi restartuje).
  @Test func linijaKlawiszyRestartJakWiersz() {
    let rows = [UpdateRow(.restartNow, "restart now", deliberate: true), UpdateRow(.later, "later")]
    var nav = UpdateNav()
    #expect(UpdateKeys.tapLine("⌘↵", nav: &nav, rows: rows, fallback: "restartNow", escape: .later) == nil,
            "pierwszy klik w ⌘↵ linii klawiszy tylko stawia fokus")
    #expect(nav.focus == "restartNow")
    #expect(UpdateKeys.tapLine("⌘↵", nav: &nav, rows: rows, fallback: "restartNow", escape: .later) == .perform(.restartNow),
            "drugi klik restartuje")
    var picked = UpdateNav()
    picked.focus = "restartNow"
    #expect(UpdateKeys.tapLine("⌘↵", nav: &picked, rows: rows, fallback: "restartNow", escape: .later) == .perform(.restartNow),
            "fokus postawiony przez człowieka: jeden klik")
    var later = UpdateNav()
    #expect(UpdateKeys.tapLine("↵", nav: &later, rows: rows, fallback: "later", escape: .later) == .perform(.later),
            "↵ na zwykłym wierszu działa od razu")
  }
}
