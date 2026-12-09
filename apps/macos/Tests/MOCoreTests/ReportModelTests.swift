// ReportModelTests (D3 v2 §6.1, §4.8, K0-16, K0-31, K0-35d; WP2-16): reguły poziomów wierszy Stanu (`StatusRules`)
// na typach MOCore — nadzorca, hooki, ruch hooków, transport i obraz modułu, sterownik, rutyny W12, łączność.
// WP2-wpiecie-3 (K0-32c, K0-40i): „Zainstaluj teraz” w wierszu „Aktualizacje” (`StatusFix.installUpdate`), wynik
// otwarcia dotyku (`TouchOpenResult`, kody `IOReturn`), historia nadzorcy (restarty, kod wyjścia), liczba projektów
// (`ProjectCount`, raport z „—” i powodem) i komplet etykiet sond `dockd doctor` (`DoctorLabels`).
import Foundation
import IOKit
import Testing
@testable import MOCore

private func snapshot(_ state: DisplayLinkState, kind: DisplayTransportKind = .usbDisplayCompat) -> CoordinatorSnapshot {
  var p = CoordinatorPolicy(available: [.usbDisplayCompat, .directUSB])
  _ = p.handle(.start(kind))
  _ = p.handle(.status(kind, DisplayTransportStatus(state: state)))
  return CoordinatorSnapshot(p)
}

@Suite struct ReportModelTests {
  @Test func nadzorcaDemona() {
    let running = SupervisorState.running(RunningDaemon(pid: 1, instanceId: "i", startedAt: 0))
    #expect(StatusRules.supervisor(running) == (.ok, nil))
    #expect(StatusRules.supervisor(.starting) == (.warn, nil) && StatusRules.supervisor(.restarting(attempt: 2)) == (.warn, nil))
    #expect(StatusRules.supervisor(.fault(.crashLoop(lastExit: .code(1)))) == (.fail, .retryDaemon))
    #expect(StatusRules.supervisor(.foreign(DaemonHolder(pid: 2, version: "0.0.9", port: 47823, source: .legacyLaunchAgent))) == (.fail, .retryDaemon))
    #expect(StatusRules.supervisor(.portConflict(PortHolder(port: 47823))) == (.fail, .retryDaemon))
    #expect(StatusRules.supervisor(.stopped) == (.warn, .retryDaemon) && StatusRules.supervisor(.stopping) == (.info, nil))
    #expect(StatusRules.supervisor(nil) == (.info, nil))                // tryb deweloperski bez nadzorcy
  }

  @Test func hookiIOstrzezenia() {
    #expect(StatusRules.hooks(HooksVerdict(state: .current)) == (.ok, nil))
    #expect(StatusRules.hooks(HooksVerdict(state: .outdated, outdatedReasons: [.reported])) == (.warn, .updateHooks))
    #expect(StatusRules.hooks(HooksVerdict(state: .missing)) == (.warn, .installHooks))
    #expect(StatusRules.hooks(HooksVerdict(state: .skipped)) == (.info, .installHooks))   // pominięte ≠ awaria (K0-16)
    #expect(StatusRules.hooks(HooksVerdict(state: .failed, failure: .contract("schema"))) == (.fail, .recheckHooks))
    #expect(StatusRules.hooks(nil) == (.info, nil))
    #expect(StatusRules.hooksWarning("shim-silent") == .fail && StatusRules.hooksWarning("claude-too-old") == .warn)
    #expect(StatusRules.hooksWarning("legacy-python-shim") == .info)
    // Ruch hooków: zainstalowane + sesje + brak zdarzeń → WARN (D3 §6.1).
    let silent = APIHooksStats(observed: 0)
    #expect(StatusRules.hooksTraffic(installed: true, stats: silent, sessions: 2) == .warn)
    #expect(StatusRules.hooksTraffic(installed: true, stats: silent, sessions: 0) == .info)
    #expect(StatusRules.hooksTraffic(installed: false, stats: silent, sessions: 2) == .info)
    #expect(StatusRules.hooksTraffic(installed: true, stats: APIHooksStats(observed: 3, lastAt: 1), sessions: 2) == .ok)
    #expect(StatusRules.hooksTraffic(installed: true, stats: nil, sessions: 2) == .info)
  }

  @Test func transportObrazISterownik() {
    #expect(StatusRules.transport(snapshot(.streaming)) == (.ok, nil))
    #expect(StatusRules.transport(snapshot(.absent)) == (.info, nil))
    #expect(StatusRules.transport(snapshot(.busy(owner: "UsbDisplay"), kind: .directUSB)) == (.warn, .retryTransport))
    #expect(StatusRules.transport(snapshot(.fault(.driverMissing))) == (.fail, .installDriver))
    #expect(StatusRules.transport(snapshot(.fault(.timeout(stage: "auth")), kind: .directUSB)) == (.fail, .retryTransport))
    #expect(StatusRules.transport(CoordinatorSnapshot(CoordinatorPolicy(available: [.usbDisplayCompat]))) == (.info, nil))
    // K0-31: „obraz niepotwierdzony” = WARN + „Widzę tablicę”.
    #expect(StatusRules.image(.unconfirmed) == (.warn, .confirmImage))
    #expect(StatusRules.image(.okDirect) == (.ok, nil) && StatusRules.image(.absent) == (.info, nil))
    #expect(StatusRules.image(.noDriver) == (.fail, .installDriver))
    let s = snapshot(.streaming, kind: .directUSB)
    #expect(StatusRules.image(s.indicator(imageProof: false)) == (.warn, .confirmImage))
    #expect(StatusRules.image(s.indicator(imageProof: true)) == (.ok, nil))
    // Sterownik: brak przy Compat FAIL, przy DirectUSB INFO (zapas).
    #expect(StatusRules.driver(.notInstalled, active: .usbDisplayCompat) == (.fail, .installDriver))
    #expect(StatusRules.driver(.outdated(found: "1.1.0"), active: .directUSB) == (.info, .installDriver))
    #expect(StatusRules.driver(.running(version: "1.2.0"), active: .usbDisplayCompat) == (.ok, nil))
  }

  @Test func rutynyLacznoscIZaufanie() {
    #expect(StatusRules.routines(nil) == .info)                          // bez W12 (WP1-E11) wiersz „—”
    let r = APIRoutinesHealth(enabled: true, due: 1, open: 1, routines: 3, detector: APIRoutineDetector(state: "idle"))
    #expect(StatusRules.routines(r) == .info)
    var e = r
    e.detector?.lastError = "timeout"
    #expect(StatusRules.routines(e) == .warn)
    #expect(StatusRules.network(online: true) == .ok && StatusRules.network(online: false) == .info && StatusRules.network(online: nil) == .info)
    #expect(StatusRules.trustedDaemon(true, supervised: true) == .ok && StatusRules.trustedDaemon(false, supervised: true) == .warn)
    #expect(StatusRules.trustedDaemon(false, supervised: false) == .info)
    let rows = [StatusRow(id: "a", group: .app, label: "a", level: .info), StatusRow(id: "b", group: .daemon, label: "b", level: .fail),
                StatusRow(id: "c", group: .module, label: "c", level: .warn)]
    #expect(StatusRules.worst(rows) == .fail && StatusRules.worst([]) == .ok)
  }

  @Test func tekstRaportuWKolejnosciGrup() {
    let rows = [StatusRow(id: "r", group: .routines, label: "Rutyny", level: .info, detail: "—"),
                StatusRow(id: "a", group: .app, label: "Wersja", level: .info, detail: "Wersja 1.0.0 (1.0.0.42)"),
                StatusRow(id: "m", group: .module, label: "Obraz", level: .warn, detail: "Moduł: obraz niepotwierdzony\nlinia 2",
                          fix: .confirmImage)]
    let rep = DiagnosticReport.make(rows: rows, log: [LogLine(source: .app, at: nil, text: "bez czasu")], redaction: Redaction(),
                                    buildInfo: .loaded(BuildInfo(buildNumber: 7)), appVersion: "1.0.0", appBuild: "1.0.0.42",
                                    projectCount: nil, generatedAt: 1_767_225_600_000)
    let t = rep.text().components(separatedBy: "\n")
    let stan = Array(t.drop { $0 != "== Status ==" }.dropFirst().prefix(3))
    #expect(stan == ["[app] INFO Wersja — Wersja 1.0.0 (1.0.0.42)",
                     "[module] WARN Obraz — Moduł: obraz niepotwierdzony ⏎ linia 2 (fix: confirmImage)",
                     "[routines] INFO Rutyny — —"])
    #expect(t.contains("created: 2026-01-01T00:00:00.000Z") && t.contains("- [app] bez czasu"))
    #expect(t.contains { $0.hasPrefix("build: build 7 · ") })
    let o = try? JSONSerialization.jsonObject(with: rep.jsonData()) as? [String: Any]
    #expect(((o?["app"] as? [String: Any])?["buildInfo"] as? [String: Any])?["buildNumber"] as? Int == 7)
    #expect(((o?["rows"] as? [[String: Any]])?.last)?["fix"] as? String == "confirmImage")
  }

  // MARK: WP2-wpiecie-3 — luki Stanu (K0-32c)

  @Test func aktualizacjeZainstalujTerazTylkoPrzyOdlozonejInstalacji() {
    let d = Date(timeIntervalSince1970: 1_767_225_600)
    // „Później” → blok instalacji odłożony: przy dostępnej wersji przycisk „Zainstaluj teraz” (ta sama ścieżka co menu).
    #expect(StatusRules.updates(.available(version: "1.2.0", reminder: true), installDeferred: true) == (.info, .installUpdate))
    #expect(StatusRules.updates(.available(version: "1.2.0", reminder: false), installDeferred: true) == (.info, .installUpdate))
    // Bez odłożonego bloku (przypomnienie Sparkle bez zgody) — bez przycisku; zgodę daje okno Sparkle.
    #expect(StatusRules.updates(.available(version: "1.2.0", reminder: true), installDeferred: false) == (.info, nil))
    // Odłożony blok przy innych stanach widoku (spóźnione zdarzenia Sparkle) — przycisk zostaje, bo blok czeka.
    for s in [UpdateRowState.checking, .checked(at: d), .failed(errorClass: "NSURLErrorDomain:-1009", lastOK: d), .neverChecked,
              .waitingForIdle(version: "1.2.0", busy: 2)] {
      #expect(StatusRules.updates(s, installDeferred: true) == (.info, .installUpdate), "\(s)")
      #expect(StatusRules.updates(s, installDeferred: false) == (.info, nil), "\(s)")
    }
    // Wyłączony, nieuruchomiony albo w trakcie instalacji — nigdy.
    for s in [UpdateRowState.disabled([.noTeamID, .noPublicKey]), .notStarted, .installing(version: "1.2.0")] {
      #expect(StatusRules.updates(s, installDeferred: true).1 == nil, "\(s)")
    }
    // Poziom = `UpdateTracker.level` (WARN tylko przy wydaniu z Team ID bez klucza G1).
    #expect(StatusRules.updates(.disabled([.noPublicKey]), installDeferred: false) == (.warn, nil))
    #expect(StatusRules.updates(.disabled([.noSparkle]), installDeferred: true) == (.info, nil))
    #expect(StatusFix.installUpdate.rawValue == "installUpdate" && StatusFix.allCases.contains(.openInputMonitoring))
  }

  /// WP2-26 (D1 v2 §8.2, §11): wiersz „Model mowy” — „Pobierz model mowy” tylko przy zasobie do pobrania na macOS 26
  /// i nie w trakcie pobierania; WARN, gdy głos stoi z `model-missing` albo ostatnie pobranie nie wyszło.
  @Test func modelMowyPoziomIAkcja() {
    #expect(StatusRules.speechModel(osMajor: 26, asset: .supported, download: .idle, modelMissing: false) == (.info, .downloadSpeechModel))
    #expect(StatusRules.speechModel(osMajor: 26, asset: .supported, download: .idle, modelMissing: true) == (.warn, .downloadSpeechModel))
    #expect(StatusRules.speechModel(osMajor: 26, asset: .supported, download: .failed, modelMissing: false) == (.warn, .downloadSpeechModel))
    #expect(StatusRules.speechModel(osMajor: 26, asset: .supported, download: .running(fraction: 0.4), modelMissing: true) == (.info, nil))
    #expect(StatusRules.speechModel(osMajor: 26, asset: .installed, download: .idle, modelMissing: false) == (.ok, nil))
    #expect(StatusRules.speechModel(osMajor: 26, asset: .installed, download: .failed, modelMissing: false) == (.ok, nil))
    for a in [AssetState.unsupported, .unknown] {
      #expect(StatusRules.speechModel(osMajor: 26, asset: a, download: .idle, modelMissing: true) == (.info, nil), "\(a)")
    }
    for a in AssetState.allCases {
      #expect(StatusRules.speechModel(osMajor: 15, asset: a, download: .failed, modelMissing: true) == (.info, nil), "\(a)")
    }
    #expect(StatusFix.downloadSpeechModel.rawValue == "downloadSpeechModel")
  }

  @Test func dotykWynikOtwarciaIKodyIOReturn() {
    // Stałe = makra IOKit (`iokit_common_err(0x2e2)`, `(0x2c5)`).
    #expect(TouchOpenResult.notPermittedCode == kIOReturnNotPermitted)
    #expect(TouchOpenResult.exclusiveAccessCode == kIOReturnExclusiveAccess)
    #expect(TouchOpenResult.classify(code: kIOReturnSuccess) == .opened)
    #expect(TouchOpenResult.classify(code: kIOReturnNotPermitted) == .notPermitted)
    #expect(TouchOpenResult.classify(code: kIOReturnExclusiveAccess) == .exclusiveAccess)
    #expect(TouchOpenResult.classify(code: kIOReturnNoDevice) == .failed(code: kIOReturnNoDevice))
    // Wnioskowanie bez kodu: brak zgody = kIOReturnNotPermitted (aplikacja nawet nie próbuje otwierać).
    #expect(TouchOpenResult.infer(accessGranted: false, started: false, failedOpens: 0, touchSeen: false) == .notPermitted)
    #expect(TouchOpenResult.infer(accessGranted: false, started: true, failedOpens: 3, touchSeen: true) == .notPermitted)
    #expect(TouchOpenResult.infer(accessGranted: true, started: false, failedOpens: 0, touchSeen: false) == .notStarted)
    #expect(TouchOpenResult.infer(accessGranted: true, started: true, failedOpens: 0, touchSeen: false) == .opened)
    #expect(TouchOpenResult.infer(accessGranted: true, started: true, failedOpens: 2, touchSeen: false) == .retrying(attempts: 2))
    #expect(TouchOpenResult.infer(accessGranted: true, started: true, failedOpens: 2, touchSeen: true) == .opened)
    // Kod z `TouchInput` (gdy go wystawi) ma pierwszeństwo przed wnioskowaniem.
    #expect(TouchOpenResult.infer(accessGranted: true, started: true, failedOpens: 1, touchSeen: false,
                                  lastCode: kIOReturnExclusiveAccess) == .exclusiveAccess)
    #expect(TouchOpenResult.infer(accessGranted: false, started: false, failedOpens: 0, touchSeen: false, lastCode: 0) == .opened)
    // Poziomy D3 §6.1: kIOReturnNotPermitted → FAIL przy module + Monitorowanie wejścia.
    #expect(StatusRules.touch(.notPermitted, modulePresent: true) == (.fail, .openInputMonitoring))
    #expect(StatusRules.touch(.notPermitted, modulePresent: false) == (.warn, .openInputMonitoring))
    #expect(StatusRules.touch(.exclusiveAccess, modulePresent: true) == (.fail, nil))
    #expect(StatusRules.touch(.exclusiveAccess, modulePresent: false) == (.warn, nil))
    #expect(StatusRules.touch(.failed(code: kIOReturnNoDevice), modulePresent: true) == (.fail, nil))
    #expect(StatusRules.touch(.retrying(attempts: 1), modulePresent: true) == (.warn, nil))
    #expect(StatusRules.touch(.retrying(attempts: 1), modulePresent: false) == (.info, nil))
    #expect(StatusRules.touch(.opened, modulePresent: true) == (.ok, nil))
    #expect(StatusRules.touch(.notStarted, modulePresent: true) == (.info, nil))
  }

  @Test func historiaNadzorcyRestartyIKodWyjscia() {
    let running = SupervisorState.running(RunningDaemon(pid: 7, instanceId: "i", startedAt: 0))
    var h = SupervisorHistory()
    #expect(h.restarts == 0 && h.lastExit == nil)
    for s: SupervisorState in [.starting, running, .unhealthy, .restarting(attempt: 1), .starting, running,
                               .restarting(attempt: 2), .restarting(attempt: 2), .starting] {
      h.observe(s)
    }
    #expect(h.restarts == 2 && h.lastExit == nil)          // ten sam stan dwa razy z rzędu = jeden restart
    h.observe(.fault(.crashLoop(lastExit: .code(3))))
    #expect(h.restarts == 2 && h.lastExit == .code(3))     // kod znany tylko z crash-loop
    h.observe(.starting)                                    // „Uruchom ponownie” (retry) — licznik od startu aplikacji
    h.observe(.restarting(attempt: 1))
    h.observe(.fault(.crashLoop(lastExit: .signal(9))))
    #expect(h.restarts == 3 && h.lastExit == .signal(9))
    h.observe(.fault(.launchFailed("NSPOSIXErrorDomain#2")))
    #expect(h.lastExit == .signal(9))                      // inne faulty nie niosą kodu — zostaje ostatni znany
  }

  @Test func liczbaProjektowZTrasyIRaportZPowodem() throws {
    let body = Data(#"{"ok":true,"rev":7,"projects":[{"id":"p_3f9a1c2b","label":"a","cwd":"/Users/jan/a","lastUsedAt":1,"mode":"default"},{"id":"p_00000001","label":"b","cwd":"/Users/jan/b","lastUsedAt":2,"mode":"plan"}],"suggestions":[{"cwd":"/Users/jan/c","label":"c","lastSeenAt":3}]}"#.utf8)
    #expect(ProjectCount.from(status: 200, body: body) == .known(2))          // podpowiedzi się nie liczą
    #expect(ProjectCount.from(status: 200, body: Data(#"{"ok":true,"rev":0,"projects":[]}"#.utf8)) == .known(0))
    #expect(ProjectCount.from(status: 404, body: Data("Not found".utf8)) == .routeMissing)   // dziś: trasa po WP1-D7
    #expect(ProjectCount.from(status: 200, body: Data(#"{"ok":true}"#.utf8)) == .unavailable)
    #expect(ProjectCount.from(status: 200, body: Data("[]".utf8)) == .unavailable)
    #expect(ProjectCount.from(status: 503, body: nil) == .unavailable && ProjectCount.from(status: nil, body: body) == .unavailable)
    #expect(ProjectCount.known(2).count == 2 && ProjectCount.routeMissing.count == nil)
    // Raport: bez liczby „—” z powodem (domyślnie: po WP1-D7), z liczbą — sama liczba; nigdy lista.
    let none = DiagnosticReport.make(rows: [], log: [], redaction: Redaction(), buildInfo: .missing, appVersion: nil,
                                     appBuild: nil, projectCount: nil, generatedAt: 0)
    #expect(none.text().contains("projects: — (po WP1-D7 — demon nie ma jeszcze trasy GET /api/projects)"))
    let o = try #require(try JSONSerialization.jsonObject(with: none.jsonData()) as? [String: Any])
    #expect(o["projectCount"] == nil && o["projectCountNote"] as? String == DiagnosticReport.projectCountPending)
    let other = DiagnosticReport.make(rows: [], log: [], redaction: Redaction(home: "/Users/jan", userName: "jan"),
                                      buildInfo: .missing, appVersion: nil, appBuild: nil, projectCount: nil,
                                      projectCountNote: "demon nie odpowiada (/Users/jan/x)", generatedAt: 0)
    #expect(other.text().contains("projects: — (demon nie odpowiada (~/x))"))   // powód też po redakcji
    let known = DiagnosticReport.make(rows: [], log: [], redaction: Redaction(), buildInfo: .missing, appVersion: nil,
                                      appBuild: nil, projectCount: 4, generatedAt: 0)
    #expect(known.text().contains("projects: 4\n") && !known.text().contains("projects: —"))
    let k = try #require(try JSONSerialization.jsonObject(with: known.jsonData()) as? [String: Any])
    #expect(k["projectCount"] as? Int == 4 && k["projectCountNote"] == nil)
  }

  @Test func etykietySondDoctorKompletne() {
    // Probe ze wszystkimi sekcjami → każda linia `doctorLines()` ma etykietę z `DoctorLabels.all` (w tej kolejności);
    // nowa linia w DaemonJSON bez tłumaczenia w aplikacji = czerwony test.
    var p = APIProbe()
    for b in ["claude", "codex", "whisper", "ffmpeg"] { p.bins[b] = APIProbeBin(path: "/HOME/bin/\(b)", ok: true, source: "settings") }
    p.voice = APIProbe.Voice(wav: true, backend: "auto")
    p.claudeState = "found"
    p.claudeVersion = "2.1.310"
    p.claudeMinOk = true
    p.claudeMin = "2.1.303"
    p.claudeLoggedIn = true
    p.claudeFlagsPresent = true
    p.claudeFlagsMissing = []
    p.claudeFlagsRequired = ["--name"]
    p.claudeAgentsOk = true
    p.claudeAgentsLastSuccessAgeMs = 1000
    p.lockOk = true
    p.lockPid = 4242
    p.socketOk = true
    p.socketIsSocket = true
    p.socketMode = "0600"
    p.hostsCount = 1
    p.hostsList = [APIHostSummary(app: "obsidian", pid: 77, slot: 0, terminals: 2)]
    p.portListening = true
    p.port = 47900
    p.deep = APIProbe.Deep(ok: true, ms: 812)
    p.hooksClaude = APIProbeCheck(level: .ok, detail: "aktualne")
    p.hooksCodex = APIProbeCheck(level: .info, detail: "pominięte")
    p.launcher = APIProbeCheck(level: .ok, detail: "ok")
    p.legacyShimPy = APIProbe.LegacyShim(path: "/HOME/x/dock-hook.py", present: true, referenced: false)
    p.nodePath = APIProbe.NodePath(path: "/HOME/bin/node", source: "settings", bundle: false)
    p.tccTerminal = "ok"
    p.config = APIProbe.Profile(ownerNameSet: true, language: "pl", voiceBackend: "auto", routinesEnabled: true)
    #expect(p.doctorLines().map(\.label) == DoctorLabels.all)
    #expect(Set(DoctorLabels.all).count == DoctorLabels.all.count)
    // Warianty stanu Claude Code nie dokładają nowych etykiet.
    for state in ["pending", "missing"] {
      p.claudeState = state
      #expect(Set(p.doctorLines().map(\.label)).isSubset(of: Set(DoctorLabels.all)), "\(state)")
    }
  }
}
