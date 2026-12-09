// Redakcja dziennika (K0-32, K0-32a; D3 v2 §6.2, §14.2): linie budowane bez treści (SafeLog) i druga linia
// obrony dla raportu (Redaction). Przypadki wzorcowe: linia stuknięcia i linia Evict. Od WP2-16: raport
// diagnostyczny (`DiagnosticReport` = Stan + 400 linii `LogTail` po redakcji) z wzorcowych logów trzech źródeł —
// bez tekstu spod palca (`textContent`), tytułów okien, imienia właściciela, ścieżki domowej i sekretów.
import Foundation
import Testing
@testable import MOCore

@Suite struct RedactionTests {
  let r = Redaction(home: "/Users/jan", userName: "jan", ownerName: "Tadeusz")

  // MARK: linia stuknięcia

  @Test func liniaStuknieciaZSondyBezTekstu() {
    // Sonda podała więcej niż powinna (tekst elementu, stare pole "el"): w linii zostają tylko x, y, znacznik i klasy.
    let probe = #"{"x":360,"y":180,"tag":"DIV","cls":"card active","text":"Tajny plan","el":"DIV.card Tajny plan"}"#
    let line = SafeLog.tap(x: 0.5, y: 0.25, probe: probe)
    #expect(line == #"stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card.active"}"#)
    #expect(!line.contains("Tajny") && !line.contains("plan"))
    // Druga linia obrony nie psuje linii w nowym formacie.
    #expect(r.line(line) == line)
  }

  @Test func liniaStuknieciaBezElementuIBezWyniku() {
    #expect(SafeLog.tap(x: 0, y: 1, probe: #"{"x":0,"y":720,"tag":null,"cls":null}"#)
      == #"stuknięcie 0.000,1.000 → {"x":0,"y":720,"el":null}"#)
    #expect(SafeLog.tap(x: 0.1, y: 0.2, probe: nil) == "stuknięcie 0.100,0.200 → ?")
    #expect(SafeLog.tap(x: 0.1, y: 0.2, probe: "nie json") == "stuknięcie 0.100,0.200 → ?")
  }

  @Test func liniaStuknieciaKlasyPrzycieteIZnakiObceOdrzucone() {
    let cls = String(repeating: "a", count: 38) + " bbbbbb"     // 45 znaków: po 40 zostaje „a…a bb”
    let line = SafeLog.tap(x: 0, y: 0, probe: #"{"x":1,"y":2,"tag":"SPAN\"><x","cls":""# + cls + #""}"#)
    #expect(line.contains(#""el":"SPANx."# + String(repeating: "a", count: 38) + ".b\""))
    #expect(!line.contains("bb\""))
  }

  @Test func liniaStuknieciaStaryFormatPoRedakcji() {
    let old = #"ekranik: stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card active Umowa z klientem Kowalski"}"#
    let out = r.line(old)
    #expect(out == #"ekranik: stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card"}"#)
    for w in ["Umowa", "klientem", "Kowalski", "active"] { #expect(!out.contains(w)) }
  }

  // MARK: linia Evict

  @Test func skrotTytuluToPrefiksSHA256() {
    #expect(SafeLog.titleTag("abc") == "ba7816bf")           // SHA-256("abc") = ba7816bf8f01cfea…
    #expect(SafeLog.titleTag("") == "")
    #expect(SafeLog.titleTag("Umowa — poufne") != SafeLog.titleTag("Umowa — poufne."))
    #expect(SafeLog.titleTag("Zażółć gęślą jaźń").count == 8)
    #expect(SafeLog.titleLen("Zażółć") == 6)
  }

  @Test func liniaEvictBezTytulu() {
    let title = "Umowa — poufne"
    let line = "przeniesiono okno " + SafeLog.window(app: "Safari", titleLen: SafeLog.titleLen(title), titleTag: SafeLog.titleTag(title))
      + " z modułu na główny ekran (-800,30 → 120,80)"
    #expect(line == "przeniesiono okno Safari (tytuł 14 zn., #\(SafeLog.titleTag(title))) z modułu na główny ekran (-800,30 → 120,80)")
    #expect(!line.contains("Umowa") && !line.contains("poufne"))
    #expect(r.line(line) == line)
    #expect(SafeLog.window(app: "Finder", titleLen: 0, titleTag: "") == "Finder (bez tytułu)")
  }

  @Test func liniaEvictStaryFormatPoRedakcji() {
    let old = "ekranik: nie przeniosłem okna Ustawienia systemowe „Prywatność i ochrona — Jan Kowalski” z modułu (AX -25204) — ponowię za 30 s"
    let out = r.line(old)
    #expect(out == "ekranik: nie przeniosłem okna Ustawienia systemowe „<redacted>” z modułu (AX -25204) — ponowię za 30 s")
    #expect(!out.contains("Kowalski") && !out.contains("Prywatność"))
  }

  // MARK: ścieżki, użytkownik, imię, sekrety

  @Test func sciezkaDomowaINazwaUzytkownika() {
    #expect(r.line("log: /Users/jan/Library/Logs/modular-context/dockd.stderr.log") == "log: ~/Library/Logs/modular-context/dockd.stderr.log")
    #expect(r.line("cwd=/Users/jan") == "cwd=~")
    #expect(r.line("inny /Users/janek/x") == "inny /Users/janek/x")
    #expect(r.line("właściciel procesu: jan (uid 501)") == "właściciel procesu: <user> (uid 501)")
    #expect(r.line("/private/var/folders/jan/T") == "/private/var/folders/<user>/T")
    #expect(r.line("janusz i com.jan.app") == "janusz i com.jan.app")
  }

  @Test func imieWlascicielaNieTrafiaDoRaportu() {
    let out = r.line("prompt dla Tadeusz, Tadeusza i TADEUSZOWI; Tadeuszowicz zostaje")
    #expect(out == "prompt dla <owner>, <owner> i <owner>; Tadeuszowicz zostaje")
    #expect(!out.lowercased().contains("tadeusz,"))
    #expect(Redaction(ownerName: "K").line("K i K") == "K i K")      // za krótkie imię: bez reguły
  }

  @Test func sekrety() {
    #expect(r.line("klucz sk-ant-api03-AbC_d-123 koniec") == "klucz <redacted> koniec")
    #expect(r.line("Authorization: Bearer eyJhbGciOi.abc") == "Authorization: Bearer <redacted>")
    #expect(r.line("GET /api/x?token=abc123&a=1") == "GET /api/x?token=<redacted>")
    let hex40 = String(repeating: "0123456789", count: 4)
    #expect(r.line("host.token \(hex40)") == "host.token <redacted>")
    let sha = String(repeating: "ab", count: 32)
    #expect(r.line(#"{"dockdSHA256":"\#(sha)"}"#) == #"{"dockdSHA256":"\#(sha)"}"#)
    #expect(r.line("sha256=\(sha) ok") == "sha256=\(sha) ok")
    #expect(r.line("tag #3fa2b1c0") == "tag #3fa2b1c0")            // skrót tytułu (8 hex) zostaje
  }

  @Test func wieleLiniiIPustaRedakcja() {
    #expect(r.text("a /Users/jan\n\nb jan") == "a ~\n\nb <user>")
    #expect(Redaction().line("/Users/jan „tytuł”") == "/Users/jan „<redacted>”")
  }

  // MARK: raport diagnostyczny z wzorcowych logów (WP2-16, K0-32)

  /// Trzy logi w starym i nowym formacie, z treścią, która nie może trafić do raportu.
  static func modelLogs(in dir: URL) throws -> [(LogSource, String)] {
    let t0 = 1_767_225_600_000.0
    func ts(_ d: Double) -> String { LogLineFormat.timestamp(ms: t0 + d) }
    let app = dir.appendingPathComponent("moduleone-app.log").path
    let dockd = dir.appendingPathComponent("dockd.log").path
    let err = dir.appendingPathComponent("dockd.stderr.log").path
    let appLines = [
      "\(ts(1)) lifecycle.log pid 501 wersja 1.0.0 (1.0.0.42) język pl",
      // Stary format sondy stuknięcia (textContent elementu w polu "el") i Evict z tytułem okna w „…”.
      #"\#(ts(2)) stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card active Umowa z klientem Kowalski"}"#,
      "\(ts(3)) nie przeniosłem okna Ustawienia systemowe „Prywatność i ochrona — Jan Kowalski” z modułu (AX -25204)",
      "\(ts(4)) ścieżki: /Users/jan/Library/Logs/modular-context, właściciel jan, imię Tadeusz, Tadeusza",
      "\(ts(5)) klucz sk-ant-api03-SEKRET_123 i Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.tajne",
      "\(ts(6)) host.token \(String(repeating: "0123456789abcdef", count: 4))",
    ]
    try Data(appLines.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: app))
    let daemonLines = (0..<450).map { "\(ts(Double(10 + $0))) hooks.observe event=Stop sid=s\($0) cwd=/Users/jan/projekty/tajny-projekt" }
    try Data(daemonLines.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: dockd))
    try Data("\(ts(500)) BŁĄD: GET /api/x?token=abc123 dla Tadeusz\n    at /Users/jan/Applications/moduleONE.app/x.cjs:1\n".utf8)
      .write(to: URL(fileURLWithPath: err))
    return [(.app, app), (.daemon, dockd), (.daemonStderr, err)]
  }

  @Test func raportZWzorcowychLogowBezTresciTytulowIImienia() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-wp2-16-raport-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = try RedactionTests.modelLogs(in: dir)
    // Najstarsze linie aplikacji (t0+1…6) wypadają poza 400 przy 450 liniach demona — raport bierze więc linie
    // z całego zakresu: test sprawdza ogon i osobno całość (limit 0).
    let rows = [
      StatusRow(id: "claude.binary", group: .claude, label: "Claude Code", level: .ok, detail: "/Users/jan/.local/bin/claude · wersja 2.1.310"),
      StatusRow(id: "settings.profile", group: .settings, label: "Imię i język", level: .info, detail: "imię Tadeusz · język pl"),
      StatusRow(id: "hooks.state", group: .hooks, label: "Hooki", level: .warn, detail: "nieaktualne", fix: .updateHooks),
    ]
    for limit in [LogTail.defaultLimit, 0] {
      let lines = LogTail.tail(files: files, limit: limit)
      let report = DiagnosticReport.make(rows: rows, log: lines, redaction: r, buildInfo: .missing, appVersion: "1.0.0",
                                         appBuild: "1.0.0.42", projectCount: 3, generatedAt: 1_767_225_600_000, limit: limit)
      #expect(limit == 0 || report.log.count == 400)
      let text = report.text()
      let json = String(decoding: report.jsonData(), as: UTF8.self)
      for out in [text, json] {
        for w in ["Umowa", "klientem", "Kowalski", "Prywatność", "Tadeusz", "/Users/jan", "sk-ant", "SEKRET", "eyJhbGci",
                  "abc123", "0123456789abcdef", "tajne"] {
          #expect(!out.contains(w), "\(limit): „\(w)” w raporcie")
        }
        #expect(out.contains("~/.local/bin/claude") && out.contains("<owner>"))
      }
      let o = try #require(try JSONSerialization.jsonObject(with: report.jsonData()) as? [String: Any])
      #expect(o["schema"] as? String == "moduleone-diagnostics/1" && o["ownerNameSet"] as? Bool == true)
      #expect(o["projectCount"] as? Int == 3 && (o["rows"] as? [Any])?.count == 3 && o["log"] is [String])
      #expect((o["app"] as? [String: Any])?["buildInfoState"] as? String == "missing")
      #expect(text.contains("build: nieznany build") && text.contains("[hooks] WARN Hooki — nieaktualne (fix: updateHooks)"))
    }
    // Całość (limit 0): linie aplikacji są, ale po redakcji.
    let all = DiagnosticReport.make(rows: [], log: LogTail.tail(files: files, limit: 0), redaction: r, buildInfo: .missing,
                                    appVersion: nil, appBuild: nil, projectCount: nil, generatedAt: 0, limit: 0)
    #expect(all.log.contains { $0.hasSuffix(#"[app] stuknięcie 0.500,0.250 → {"x":360,"y":180,"el":"DIV.card"}"#) })
    #expect(all.log.contains { $0.contains("[app] nie przeniosłem okna Ustawienia systemowe „<redacted>” z modułu") })
    #expect(all.log.contains { $0.contains("[dockd.stderr]     at ~/Applications/moduleONE.app/x.cjs:1") })
    #expect(all.log.count == 6 + 450 + 2)
  }

  @Test func raportBezImieniaGdyNieUstawione() {
    let report = DiagnosticReport.make(rows: [], log: [], redaction: Redaction(home: "/Users/jan", userName: "jan", ownerName: "  "),
                                       buildInfo: .missing, appVersion: nil, appBuild: nil, projectCount: nil, generatedAt: 0)
    #expect(report.ownerNameSet == false)
    #expect(report.text().contains("owner name set: no"))
    #expect(DiagnosticReport.fileName(at: Date(timeIntervalSince1970: 1_767_225_600), timeZone: TimeZone(identifier: "Europe/Warsaw")!)
      == "moduleONE-raport-20260101-0100.zip")
  }
}
