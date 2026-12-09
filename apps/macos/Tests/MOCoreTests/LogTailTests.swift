// LogTailTests (D3 v2 §6.2, §3.1 pkt 1, §14.2; K0-32, K0-32b; WP2-16): znacznik czasu jak `dockd.log`
// (`toISOString`), plik `moduleone-app.log` z rotacją 2 × 5 MB i prawami 0600, odczyt ogona z kopią `.1`, scalenie
// trzech logów (aplikacja, demon, wyjście demona) po czasie i ostatnie 400 linii. Pliki w katalogu tymczasowym testu.
import Foundation
import Testing
@testable import MOCore

private func tempDir() throws -> URL {
  let u = FileManager.default.temporaryDirectory.appendingPathComponent("mo-wp2-16-logtail-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
  return u
}

private func mode(_ path: String) -> Int {
  ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

/// T0 = 2026-01-01T00:00:00.000Z.
private let T0 = 1_767_225_600_000.0

private func ts(_ dms: Double) -> String { LogLineFormat.timestamp(ms: T0 + dms) }

@Suite(.serialized) struct LogTailTests {
  // MARK: format

  @Test func znacznikJakToISOString() {
    #expect(LogLineFormat.timestamp(ms: T0) == "2026-01-01T00:00:00.000Z")
    #expect(LogLineFormat.timestamp(ms: T0 + 86_399_999) == "2026-01-01T23:59:59.999Z")
    #expect(LogLineFormat.timestamp(ms: 951_782_400_123) == "2000-02-29T00:00:00.123Z")
    #expect(LogLineFormat.line(ms: T0, message: "a\nb\r\nc") == "2026-01-01T00:00:00.000Z a ⏎ b ⏎ c\n")
    for ms in [T0, T0 + 1, T0 + 59_999, 951_782_400_123.0] {
      let p = LogLineFormat.parse(Substring(LogLineFormat.timestamp(ms: ms) + " x"))
      #expect(p?.ms == ms && p?.rest == "x", "\(ms)")
    }
  }

  @Test func parsowanieZnacznikow() {
    #expect(LogLineFormat.parse("2026-01-01T00:00:01Z start")?.ms == T0 + 1000)       // bez milisekund
    #expect(LogLineFormat.parse("[2026-01-01T00:00:01.5Z] x")?.ms == T0 + 1500)        // w nawiasach, ułamek 1 cyfra
    #expect(LogLineFormat.parse("[2026-01-01T00:00:01.5Z] x")?.rest == "x")
    for bad in ["2026-01-01 00:00:01Z x", "2026-01-01T00:00:01+01:00 x", "2026-13-01T00:00:01Z", "ekranik: x",
                "2026-01-01T25:00:00Z x", "", "[2026-01-01T00:00:01Z x"] {
      #expect(LogLineFormat.parse(Substring(bad)) == nil, "\(bad)")
    }
  }

  @Test func linieBezZnacznikaDziedzicząCzas() {
    let text = "wstęp bez czasu\n\(ts(1000)) dockd.start pid=1\n    at Object.<anonymous> (dockd.cjs:1)\n\n\(ts(2000)) dockd.ready\n"
    let l = LogTail.parse(text, source: .daemonStderr, fallbackAt: 5)
    #expect(l.map(\.text) == ["wstęp bez czasu", "dockd.start pid=1", "    at Object.<anonymous> (dockd.cjs:1)", "dockd.ready"])
    #expect(l.map(\.at) == [T0 + 1000, T0 + 1000, T0 + 1000, T0 + 2000])
    // Plik bez żadnego znacznika (np. sam ślad stosu): czas modyfikacji pliku.
    let none = LogTail.parse("Error: x\n  at y\n", source: .daemonStderr, fallbackAt: T0 + 7)
    #expect(none.map(\.at) == [T0 + 7, T0 + 7])
    #expect(LogTail.parse("x\n", source: .app).first?.at == nil)
    // Długa linia przycięta.
    let long = LogTail.parse("\(ts(0)) " + String(repeating: "a", count: 5000), source: .app)
    #expect(long.first?.text.count == LogTail.maxLineChars + 1 && long.first?.text.hasSuffix("…") == true)
  }

  // MARK: scalenie

  @Test func scalenieTrzechLogowPoCzasie() {
    let app = LogTail.parse("\(ts(1)) lifecycle.log start\n\(ts(5)) stan: akcja refresh\n", source: .app)
    let daemon = LogTail.parse("\(ts(2)) dockd.start pid=4242\n\(ts(5)) hooks.observe event=Stop\n", source: .daemon)
    let stderr = LogTail.parse("\(ts(2)) dockd.start pid=4242\n\(ts(3)) ostrzeżenie node\n", source: .daemonStderr)
    let m = LogTail.merge([app, daemon, stderr])
    #expect(m.map(\.text) == ["lifecycle.log start", "dockd.start pid=4242", "ostrzeżenie node", "stan: akcja refresh",
                              "hooks.observe event=Stop"])
    #expect(m.map(\.source) == [.app, .daemon, .daemonStderr, .app, .daemon])     // równy czas: kolejność wejścia
    #expect(m[1].rendered == "2026-01-01T00:00:00.002Z [dockd] dockd.start pid=4242")
    // Ta sama linia aplikacji dwa razy zostaje (to dwa zdarzenia), lustro demona w stderr — raz.
    let twice = LogTail.parse("\(ts(1)) x\n\(ts(1)) x\n", source: .app)
    #expect(LogTail.merge([twice]).count == 2)
  }

  @Test func ostatnie400Linii() {
    let a = LogTail.parse((0..<300).map { "\(ts(Double($0) * 2)) app \($0)" }.joined(separator: "\n"), source: .app)
    let d = LogTail.parse((0..<300).map { "\(ts(Double($0) * 2 + 1)) dockd \($0)" }.joined(separator: "\n"), source: .daemon)
    let m = LogTail.merge([a, d])
    #expect(m.count == 400 && LogTail.defaultLimit == 400)
    #expect(m.first?.text == "app 100" && m.last?.text == "dockd 299")
    #expect(zip(m, m.dropFirst()).allSatisfy { ($0.at ?? 0) <= ($1.at ?? 0) })
    #expect(LogTail.merge([a, d], limit: 3).map(\.text) == ["dockd 298", "app 299", "dockd 299"])
  }

  // MARK: pliki

  @Test func ogonPlikuZKopiaPoRotacji() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let p = dir.appendingPathComponent("dockd.log").path
    try Data("\(ts(1)) stara 1\n\(ts(2)) stara 2\n".utf8).write(to: URL(fileURLWithPath: p + ".1"))
    try Data("\(ts(3)) nowa 3\n".utf8).write(to: URL(fileURLWithPath: p))
    let all = try #require(LogTail.readTail(path: p))
    #expect(LogTail.parse(all, source: .daemon).map(\.text) == ["stara 1", "stara 2", "nowa 3"])
    // Limit bajtów: pierwsza ucięta linia odrzucona.
    // 66 B = bieżący (32 B) + ostatnie 34 B kopii: koniec linii 1 i cała linia 2.
    let cut = try #require(LogTail.readTail(path: p, maxBytes: 66))
    #expect(LogTail.parse(cut, source: .daemon).map(\.text) == ["stara 2", "nowa 3"])
    #expect(LogTail.readTail(path: dir.appendingPathComponent("nie-ma.log").path) == nil)
  }

  @Test func tailTrzechPlikowIBrakujacyPlik() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let app = dir.appendingPathComponent("moduleone-app.log").path
    let dockd = dir.appendingPathComponent("dockd.log").path
    let err = dir.appendingPathComponent("dockd.stderr.log").path
    try Data((0..<250).map { "\(ts(Double($0) * 3)) app \($0)" }.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: app))
    try Data((0..<250).map { "\(ts(Double($0) * 3 + 1)) dockd \($0)" }.joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: dockd))
    try Data("\(ts(1000)) BŁĄD\n  ślad\n".utf8).write(to: URL(fileURLWithPath: err))
    let t = LogTail.tail(files: [(.app, app), (.daemon, dockd), (.daemonStderr, err)])
    #expect(t.count == 400)
    #expect(Set(t.map(\.source)) == [.app, .daemon, .daemonStderr])
    #expect(t.suffix(3).map(\.text) == ["dockd 249", "BŁĄD", "  ślad"])     // stderr najpóźniej (t0 + 1000)
    #expect(t.contains { $0.text == "  ślad" && $0.at == T0 + 1000 })
    let one = LogTail.tail(files: [(.app, app), (.daemon, dir.appendingPathComponent("brak.log").path)])
    #expect(one.count == 250 && one.allSatisfy { $0.source == .app })
  }

  // MARK: zapis moduleone-app.log (K0-32b)

  @Test func zapisPlikuAplikacjiPrawaIFormat() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let logs = dir.appendingPathComponent("Logs/modular-context").path          // katalogu jeszcze nie ma
    let path = (logs as NSString).appendingPathComponent("moduleone-app.log")
    var clock = T0
    let f = AppLogFile(path: path, now: { clock })
    #expect(f.write("lifecycle.log pid 1"))
    clock += 1
    #expect(f.write("dwie\nlinie"))
    f.close()
    #expect(mode(path) == 0o600 && mode(logs) == 0o700)
    let text = try String(contentsOfFile: path, encoding: .utf8)
    #expect(text == "2026-01-01T00:00:00.000Z lifecycle.log pid 1\n2026-01-01T00:00:00.001Z dwie ⏎ linie\n")
    // Po zamknięciu dopisuje dalej (O_APPEND), istniejący plik z innymi prawami wraca do 0600.
    _ = chmod(path, 0o644)
    #expect(f.write("trzecia"))
    #expect(mode(path) == 0o600)
    #expect(LogTail.parse(try String(contentsOfFile: path, encoding: .utf8), source: .app).map(\.text)
      == ["lifecycle.log pid 1", "dwie ⏎ linie", "trzecia"])
  }

  @Test func rotacjaDwaPliki() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("moduleone-app.log").path
    var clock = T0
    let f = AppLogFile(path: path, maxBytes: 2048, now: { clock })
    #expect(AppLogFile.defaultMaxBytes == 5 * 1024 * 1024)
    let msg = String(repeating: "x", count: 75)                               // 24 + 1 + 4 + 75 + 1 = 105 B na linię
    for i in 0..<100 {
      clock = T0 + Double(i)
      #expect(f.write("\(String(format: "%03d", i)) \(msg)"))
    }
    f.close()
    let size = { (p: String) in ((try? FileManager.default.attributesOfItem(atPath: p))?[.size] as? NSNumber)?.intValue ?? -1 }
    #expect(size(path) <= 2048 && size(f.rotatedPath) <= 2048 && size(f.rotatedPath) > 0)
    #expect(!FileManager.default.fileExists(atPath: path + ".2"))             // najwyżej dwa pliki
    #expect(mode(path) == 0o600)
    // Ogon czyta `.1` + bieżący: ostatnie linie w kolejności, bez dziur na granicy rotacji.
    let t = LogTail.tail(files: [(.app, path)])
    let nums = t.compactMap { Int($0.text.prefix(3)) }
    #expect(nums.last == 99 && nums == Array((nums.first ?? 0)...99))
  }

  @Test func zapisDoNiedostepnegoMiejscaNieRzuca() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let blocker = dir.appendingPathComponent("plik")
    try Data("x".utf8).write(to: blocker)
    var clock = T0
    let f = AppLogFile(path: blocker.appendingPathComponent("moduleone-app.log").path, now: { clock })  // rodzic to plik
    #expect(!f.write("a"))
    clock += 1000
    #expect(!f.write("b"))                                                   // wyłączony na 30 s, bez ponownej próby
    // Katalog zamiast pliku logu — odmowa, bez zapisu.
    let asDir = dir.appendingPathComponent("katalog.log")
    try FileManager.default.createDirectory(at: asDir, withIntermediateDirectories: false)
    #expect(!AppLogFile(path: asDir.path, now: { T0 }).write("c"))
  }
}
