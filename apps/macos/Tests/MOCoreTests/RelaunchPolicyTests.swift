// Polityki aktualizacji (WP2-21a; D4 v2 §10.2, D3 v2 §13.8, K0-07): wektory `RelaunchPolicy` z wiersza WP2-21a,
// czekanie na bezczynność, bramka startu aktualizatora (Team ID, klucz G1, kanał), kanał beta, klasy błędów Sparkle
// i stan wiersza „Aktualizacje”. Czysta logika z MOCore — bez Sparkle, bez sieci, bez AppKit.
import Foundation
import Testing
@testable import MOCore

private let key32 = Data(repeating: 7, count: 32).base64EncodedString()        // jak `generate_keys` (44 znaki)
private let feed = "https://moduleone.receptionos.com/appcast.xml"

@Suite struct RelaunchPolicyTests {
  // MARK: wektory wiersza (pierwsza liczba = zadania w toku, druga = oczekujące decyzje)

  @Test(arguments: [
    (0, 0, RelaunchDecision.now),
    (1, 0, RelaunchDecision.ask(1)),
    (0, 2, RelaunchDecision.ask(2)),
    (2, 1, RelaunchDecision.ask(3)),
  ])
  func wektoryWiersza(running: Int, pending: Int, expected: RelaunchDecision) {
    #expect(RelaunchPolicy.decide(running: running, pending: pending) == expected)
    // Ta sama decyzja z migawki demona (ten sam licznik co zamknięcie aplikacji i Relaunch: `BusySnapshot.total`).
    let s = BusySnapshot(tasksRunning: running, pending: pending, reachable: true)
    #expect(RelaunchPolicy.decide(s) == expected)
    if case let .ask(n) = expected { #expect(n == s.total) }
  }

  @Test func ujemneIPrzepelnienie() {
    #expect(RelaunchPolicy.decide(running: -3, pending: 0) == .now)
    #expect(RelaunchPolicy.decide(running: -1, pending: 2) == .ask(2))
    #expect(RelaunchPolicy.decide(running: Int.max, pending: Int.max) == .ask(Int.max))
  }

  /// Demon nieosiągalny = nic w toku (jak `applicationShouldTerminate`): instalacja od razu po zgodzie.
  @Test func nieosiagalnyDemonToNow() {
    #expect(RelaunchPolicy.decide(.unreachable) == .now)
  }

  // MARK: „Zainstaluj, gdy skończą”

  @Test func czekanieNaBezczynnosc() {
    let busy = BusySnapshot(tasksRunning: 1, pending: 1, reachable: true)
    let idle = BusySnapshot(tasksRunning: 0, pending: 0, reachable: true)
    #expect(RelaunchPolicy.idleCheck(busy, daemonRunning: true) == .wait(busy: 2))
    #expect(RelaunchPolicy.idleCheck(idle, daemonRunning: true) == .install)
    // Własny demon działa, ale nie odpowiada → nie wiadomo, czy coś przerwiemy: czekamy dalej.
    #expect(RelaunchPolicy.idleCheck(.unreachable, daemonRunning: true) == .wait(busy: nil))
    // Demona pod aplikacją nie ma (albo nie działa) → nic się nie przerwie.
    #expect(RelaunchPolicy.idleCheck(.unreachable, daemonRunning: false) == .install)
    #expect(RelaunchPolicy.idleCheck(busy, daemonRunning: false) == .install)
    #expect(RelaunchPolicy.idlePollSeconds == 10)
  }

  // MARK: bramka startu (K0-07)

  @Test func bramkaPrzepuszczaTylkoKompletnyBuild() {
    #expect(UpdaterGate.evaluate(sparkleCompiled: true, teamID: "AB12CD34EF", publicEDKey: key32, feedURL: feed).isEmpty)
  }

  @Test func bramkaAdhocIBrakKluczaG1() {
    // Dzisiejszy build adhoc z szablonem Info.plist: bez Team ID i z napisem zastępczym zamiast klucza.
    #expect(UpdaterGate.evaluate(sparkleCompiled: true, teamID: nil, publicEDKey: UpdaterGate.placeholderKey, feedURL: feed)
            == [.noTeamID, .noPublicKey])
    #expect(UpdaterGate.evaluate(sparkleCompiled: false, teamID: nil, publicEDKey: nil, feedURL: nil)
            == [.noSparkle, .noTeamID, .noPublicKey, .noFeedURL])
    #expect(UpdaterGate.evaluate(sparkleCompiled: true, teamID: "AB12CD34EF", publicEDKey: nil, feedURL: feed) == [.noPublicKey])
    #expect(UpdaterGate.evaluate(sparkleCompiled: true, teamID: "AB12CD34EF", publicEDKey: key32, feedURL: nil) == [.noFeedURL])
  }

  @Test func teamID() {
    #expect(UpdaterGate.isTeamID("HMU42KYSV9"))
    for bad in [nil, "", "hmu42kysv9", "HMU42KYSV", "HMU42KYSV90", "HMU42-YSV9", "ĄMU42KYSV9"] as [String?] {
      #expect(!UpdaterGate.isTeamID(bad), "\(bad ?? "nil")")
    }
  }

  @Test func kluczPubliczny() {
    #expect(UpdaterGate.isPublicEDKey(key32))
    #expect(UpdaterGate.isPublicEDKey(" \(key32)\n"))
    for bad in [nil, "", "   ", UpdaterGate.placeholderKey, Data(count: 31).base64EncodedString(),
                Data(count: 33).base64EncodedString(), Data(count: 64).base64EncodedString(), "nie-base64!"] as [String?] {
      #expect(!UpdaterGate.isPublicEDKey(bad), "\(bad ?? "nil")")
    }
  }

  @Test func adresKanalu() {
    #expect(UpdaterGate.isFeedURL(feed))
    #expect(UpdaterGate.isFeedURL("HTTPS://moduleone.receptionos.com/appcast.xml"))
    for bad in [nil, "", "http://moduleone.receptionos.com/appcast.xml", "file:///tmp/appcast.xml", "https:///appcast.xml",
                "https://u:p@moduleone.receptionos.com/appcast.xml", "moduleone.receptionos.com/appcast.xml"] as [String?] {
      #expect(!UpdaterGate.isFeedURL(bad), "\(bad ?? "nil")")
    }
  }

  // MARK: kanał beta i błędy Sparkle

  @Test func kanalBetaTylkoPoZgodzie() {
    #expect(UpdateChannels.allowed(betaOptIn: false).isEmpty)
    #expect(UpdateChannels.allowed(betaOptIn: true) == ["beta"])
    #expect(UpdateChannels.betaDefaultsKey == "updates.betaChannel")
  }

  @Test func klasyBledowSparkle() {
    #expect(UpdateErrorClass.classify(domain: "SUSparkleErrorDomain", code: 1001) == .noUpdate)
    #expect(UpdateErrorClass.classify(domain: "SUSparkleErrorDomain", code: 4007) == .canceled)
    #expect(UpdateErrorClass.classify(domain: "SUSparkleErrorDomain", code: 4008) == .canceled)
    #expect(UpdateErrorClass.classify(domain: "SUSparkleErrorDomain", code: 2001) == .failure("SUSparkleErrorDomain:2001"))
    #expect(UpdateErrorClass.classify(domain: "NSURLErrorDomain", code: 1001) == .failure("NSURLErrorDomain:1001"))
    #expect(UpdateErrorClass.classify(domain: "NSURLErrorDomain", code: -1009) == .failure("NSURLErrorDomain:-1009"))
  }

  // MARK: wiersz „Aktualizacje” i kropka

  @Test func wierszZBramkaIPrzedStartem() {
    let t = UpdateTracker()
    let adhoc: [UpdaterDisabledReason] = [.noTeamID, .noPublicKey]
    #expect(t.row(gate: adhoc) == .disabled(adhoc))
    #expect(UpdateTracker.level(.disabled(adhoc)) == .info)
    #expect(UpdateTracker.level(.disabled([.noSparkle])) == .info)
    // Podpis z Team ID, a bez klucza G1 albo kanału = wydanie zbudowane źle → WARN.
    #expect(UpdateTracker.level(.disabled([.noPublicKey])) == .warn)
    #expect(UpdateTracker.level(.disabled([.noFeedURL])) == .warn)
    #expect(t.row(gate: []) == .notStarted)
    #expect(!t.dot)
  }

  @Test func cyklSprawdzenia() {
    var t = UpdateTracker()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), t1 = t0.addingTimeInterval(86_400)
    t.apply(.started(lastCheck: nil))
    #expect(t.row(gate: []) == .neverChecked)
    t.apply(.started(lastCheck: t0))                     // ponowny start nie cofa daty
    #expect(t.row(gate: []) == .checked(at: t0))
    t.apply(.checking)
    #expect(t.row(gate: []) == .checking)
    t.apply(.failed(at: t1, errorClass: "NSURLErrorDomain:-1009"))
    #expect(t.row(gate: []) == .failed(errorClass: "NSURLErrorDomain:-1009", lastOK: t0))
    #expect(UpdateTracker.level(t.row(gate: [])) == .info)  // D3 §6.1: błąd kanału = INFO, nie FAIL
    t.apply(.notFound(at: t1))
    #expect(t.row(gate: []) == .checked(at: t1))
    t.apply(.notFound(at: t0))                           // spóźnione zdarzenie nie cofa daty
    #expect(t.row(gate: []) == .checked(at: t1))
  }

  @Test func lagodnePrzypomnienieIKropka() {
    var t = UpdateTracker()
    t.apply(.started(lastCheck: nil))
    t.apply(.found(version: "1.0.0-beta.2"))
    #expect(t.row(gate: []) == .available(version: "1.0.0-beta.2", reminder: false))
    #expect(!t.dot)                                      // okno Sparkle pokazane (immediateFocus) — bez kropki
    t.apply(.reminder(version: "1.0.0-beta.2"))
    #expect(t.dot)
    #expect(t.row(gate: []) == .available(version: "1.0.0-beta.2", reminder: true))
    t.apply(.attention)                                  // użytkownik zobaczył okno → kropka znika
    #expect(!t.dot)
    t.apply(.reminder(version: "1.0.0-beta.2"))
    t.apply(.sessionFinished)
    #expect(!t.dot)
    #expect(t.row(gate: []) == .available(version: "1.0.0-beta.2", reminder: false))
    t.apply(.notFound(at: Date(timeIntervalSince1970: 1_800_000_000)))   // np. wersja pominięta
    #expect(t.row(gate: []) == .checked(at: Date(timeIntervalSince1970: 1_800_000_000)))
  }

  @Test func czekanieIInstalacja() {
    var t = UpdateTracker()
    t.apply(.started(lastCheck: nil))
    t.apply(.reminder(version: "1.0.1"))
    t.apply(.waitingForIdle(busy: 3))
    #expect(!t.dot)
    #expect(t.row(gate: []) == .waitingForIdle(version: "1.0.1", busy: 3))
    t.apply(.notFound(at: Date()))                       // sprawdzenie w tle nie gubi czekającej wersji
    #expect(t.row(gate: []) == .waitingForIdle(version: "1.0.1", busy: 3))
    t.apply(.waitingForIdle(busy: nil))
    #expect(t.row(gate: []) == .waitingForIdle(version: "1.0.1", busy: nil))
    t.apply(.installing)
    #expect(t.row(gate: []) == .installing(version: "1.0.1"))
    var failedInstall = t
    failedInstall.apply(.sessionFinished)                // instalator przerwał (błąd) → „instaluję” nie wisi
    #expect(failedInstall.row(gate: []) == .available(version: "1.0.1", reminder: false))
    // Koniec sesji Sparkle przy czekaniu (np. błąd instalatora) → czekanie znika.
    var u = UpdateTracker()
    u.apply(.started(lastCheck: nil))
    u.apply(.found(version: "1.0.1"))
    u.apply(.waitingForIdle(busy: 1))
    u.apply(.sessionFinished)
    #expect(u.row(gate: []) == .available(version: "1.0.1", reminder: false))
    // Bramka zamknięta wygrywa ze wszystkim (np. wiersz po starcie nie udaje działającego aktualizatora).
    #expect(t.row(gate: [.noSparkle]) == .disabled([.noSparkle]))
  }
}

// MARK: - strażnik źródła: Sparkle tylko za `#if canImport(Sparkle)`

private let ekranik = URL(fileURLWithPath: #filePath)        // …/ekranik/Tests/MOCoreTests/RelaunchPolicyTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Build bez `vendor/` (H-D3-02, D4 §0a) składa się tylko wtedy, gdy każde `import Sparkle` i każdy typ Sparkle
/// (`SPU…`, `SUAppcast…`, `SUUpdater…`, `SUStandardVersionComparator`) w `Sources/` leży w gałęzi
/// `#if canImport(Sparkle)` (nie w `#else`). Komentarze się nie liczą. Kopia bez `vendor/` z akceptacji WP2-21a
/// sprawdza to samo kompilatorem; ten test pilnuje kolejnych pisarzy bez budowania drugiej kopii.
@Suite struct SparkleGuardTests {
  @Test func kodSparkleTylkoZaCanImport() throws {
    let src = ekranik.appendingPathComponent("Sources")
    let typ = try NSRegularExpression(pattern: #"\bimport\s+Sparkle\b|\bSPU[A-Z]\w*|\bSUAppcast\w*|\bSUUpdater\w*|\bSUStandardVersionComparator\b"#)
    let pliki = FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    var zSparkle = 0
    for plik in pliki {
      // Stos gałęzi #if: true = jesteśmy w gałęzi „Sparkle jest”.
      var stos: [Bool] = []
      for (n, surowa) in try String(contentsOf: plik, encoding: .utf8).components(separatedBy: "\n").enumerated() {
        let linia = surowa.components(separatedBy: "//").first!.trimmingCharacters(in: .whitespaces)
        if linia.hasPrefix("#if") { stos.append(linia.replacingOccurrences(of: " ", with: "") == "#ifcanImport(Sparkle)"); continue }
        if linia.hasPrefix("#elseif") || linia.hasPrefix("#else") { if !stos.isEmpty { stos[stos.count - 1] = false }; continue }
        if linia.hasPrefix("#endif") { _ = stos.popLast(); continue }
        let ns = linia as NSString
        guard typ.firstMatch(in: linia, range: NSRange(location: 0, length: ns.length)) != nil else { continue }
        zSparkle += 1
        #expect(stos.contains(true), "\(plik.lastPathComponent):\(n + 1): Sparkle poza #if canImport(Sparkle): \(linia)")
      }
      #expect(stos.isEmpty, "\(plik.lastPathComponent): niezamknięte #if")
    }
    #expect(zSparkle >= 5)                                      // Updater.swift: import, kontroler, delegaci
  }
}
