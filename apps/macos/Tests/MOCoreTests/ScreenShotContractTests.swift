// Kontrakt zrzutu ekranu w aplikacji (WP2-27 = WP5-12; D1 v2 §4.1–4.3, D1-08, D1-09, D1-25, D1-40, §7.7, §10; D3 v2
// §13.2, §13.5; K0-21, K0-21a, K0-21b, K0-32). `Sources/moduleONE/Capture/ScreenShot.swift` jest w celu wykonywalnym
// (AppKit, ScreenCaptureKit), a cel testów zależy tylko od MOCore — prawdziwego zrzutu w testach nie ma (brak sesji
// okienkowej, zgoda TCC). Dlatego, jak `LocalizableStringsTests` i strażnik `atrapaOsascriptTylkoWTestach`, test czyta
// źródło z repo (`#filePath`) i pilnuje punktów kontraktu, które łatwo zgubić przy zmianie:
//   · ekran z paskiem menu (`CGMainDisplayID`), filtr bez aplikacji moduleONE, bez kursora, jeden zrzut na prośbę;
//   · rozmiar, nazwa, plik tymczasowy, ścieżka i miniatura wyłącznie z `CaptureLogic` (żadnych stałych 1568/1280/1024,
//     3,5 MiB, `.png` w tym pliku), zapis atomowy 0600 `O_EXCL|O_NOFOLLOW` → `renamex_np(RENAME_EXCL)`, katalog 0700;
//   · zgoda: stan i prośba tylko przez `Permissions` (bez `CGPreflight…`/`CGRequest…` tutaj), prośba wyłącznie w ścieżce
//     `capture(rid:for:)` (przyjętej przez most z gestem), kolejność bramki: restart → zgoda → prośba/odmowa;
//   · odpowiedź tylko `ShotReply` przez `BoardBridge.send`, rejestracja w ewidencji mostu po sprawdzeniu widoku;
//   · D1-40: `Relaunch.now(reason: .screenRecording, …)`, licznik pracy w toku, `markScreenRelaunchNeeded`;
//   · log bez nazwy pliku, ścieżki, miniatury i `rid` (K0-32, D1 §4.5);
//   · MOCore bez AppKit i ScreenCaptureKit.
// Logikę czystą (krawędzie, nazwa, ewidencja, limit, odpowiedź) sprawdzają `CaptureLogicTests`.
import Foundation
import Testing

private let ekranikRoot = URL(fileURLWithPath: #filePath)          // …/Tests/MOCoreTests/ScreenShotContractTests.swift
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private let screenShotPath = "Sources/moduleONE/Capture/ScreenShot.swift"

private func source(_ rel: String) throws -> String {
  try String(contentsOf: ekranikRoot.appendingPathComponent(rel), encoding: .utf8)
}

/// Linie kodu bez komentarzy `//` (całe linie i końcówki od ` //`).
private func codeLines(_ s: String) -> [String] {
  s.components(separatedBy: "\n").compactMap { line in
    if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { return nil }
    if let r = line.range(of: " //") { return String(line[..<r.lowerBound]) }
    return line
  }
}

private func count(_ s: String, _ needle: String) -> Int { s.components(separatedBy: needle).count - 1 }

/// Ciało deklaracji: od linii z `signature` do klamry zamykającej na tym samym wcięciu (włącznie).
private func body(_ lines: [String], _ signature: String) -> [String] {
  guard let i = lines.firstIndex(where: { $0.contains(signature) }) else { return [] }
  let indent = lines[i].prefix(while: { $0 == " " }).count
  var out = [lines[i]]
  for l in lines[(i + 1)...] {
    out.append(l)
    if l.prefix(while: { $0 == " " }).count == indent, l.trimmingCharacters(in: .whitespaces).hasPrefix("}") { break }
  }
  return out
}

/// Wyrażenia `\(…)` w linii (z zagnieżdżonymi nawiasami).
private func interpolations(_ line: String) -> [String] {
  let c = Array(line)
  var out: [String] = []
  var i = 0
  while i + 1 < c.count {
    guard c[i] == "\\", c[i + 1] == "(" else { i += 1; continue }
    var depth = 1, j = i + 2
    while j < c.count, depth > 0 {
      if c[j] == "(" { depth += 1 } else if c[j] == ")" { depth -= 1 }
      j += 1
    }
    out.append(String(c[(i + 2)..<max(i + 2, j - 1)]))
    i = j
  }
  return out
}

/// Identyfikator jako całe słowo.
private func mentions(_ expr: String, _ ident: String) -> Bool {
  expr.range(of: "(?<![A-Za-z0-9_])\(ident)(?![A-Za-z0-9_])", options: .regularExpression) != nil
}

@Suite struct ScreenShotContractTests {
  private let src: String
  private let lines: [String]
  private let code: String

  init() throws {
    src = try source(screenShotPath)
    lines = codeLines(src)
    code = lines.joined(separator: "\n")
  }

  @Test func ekranZPaskiemMenuBezOkienModuleONEIKursora() {
    #expect(code.contains("SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true)"))
    #expect(code.contains("mainDisplay: CGMainDisplayID()"))                       // ekran z paskiem menu (K0-21)
    #expect(code.contains("content.displays.first(where: { $0.displayID == mainDisplay })"))
    #expect(code.contains("excludingPID: ProcessInfo.processInfo.processIdentifier"))
    #expect(code.contains("content.applications.filter { $0.processID == pid }"))
    #expect(code.contains("excludingApplications: own, exceptingWindows: []"))     // cała aplikacja moduleONE poza zrzutem
    #expect(code.contains("$0.owningApplication?.processID == pid"))               // zapas: jej okna z listy
    #expect(code.contains("filter.includeMenuBar = true"))
    #expect(code.contains("cfg.showsCursor = false"))
    #expect(code.contains("cfg.width = size.width") && code.contains("cfg.height = size.height"))   // ujęcie od razu ≤ 1568 px
    #expect(count(code, "SCScreenshotManager.captureImage(") == 1)                 // jedno ujęcie na prośbę (D1-09)
    #expect(code.contains("SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)"))
    for banned in ["CGWindowListCreateImage", "CGDisplayCreateImage", "including:", "SCStream(", "startCapture"] {
      #expect(!code.contains(banned), "\(banned)")
    }
  }

  @Test func rozmiarNazwaIZapisWylacznieZCaptureLogic() {
    for needle in ["CaptureLogic.fitLongEdge(px, max: CaptureLogic.longEdges[0])",
                   "CaptureLogic.afterEncoding(edge: edge, bytes: png.count)",
                   "CaptureLogic.fitLongEdge(original, max: next)",
                   "max: CaptureLogic.thumbnailLongEdge", "quality: CaptureLogic.thumbnailQuality",
                   "CaptureLogic.newName()", "CaptureLogic.tempFileName(name)", "CaptureLogic.path(directory: dir, name: name)",
                   "let dir = AppConfig.paths.captures",
                   "O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600", "fchmod(fd, 0o600)",
                   "renamex_np(tmp, final, UInt32(RENAME_EXCL))", ".posixPermissions: 0o700",
                   "\"public.png\"", "\"public.jpeg\"", "\"data:image/jpeg;base64,\""] {
      #expect(code.contains(needle), "\(needle)")
    }
    // Żadnych własnych stałych rozmiaru i nazwy: wszystko z `CaptureLogic` (K0-21a, K0-21b).
    for banned in ["1568", "1280", "1024", "3670016", "3_670_016", "360", "0.7", "\".png", ".png.tmp", "Date()",
                   "SecRandomCopyBytes", "arc4random", "NSHomeDirectory", "\"~", "removeItem"] {
      #expect(!code.contains(banned), "\(banned)")
    }
    #expect(count(code, "AppConfig.paths.captures") == 1)                          // ten sam katalog co `BoardBridge`
  }

  @Test func zgodaBezMonituIProsbaTylkoWSciezceGestu() {
    // Stan i prośba wyłącznie przez `Permissions` (odczyt bez monitu, znacznik prośby, `relaunchNeeded`).
    #expect(!code.contains("CGRequestScreenCaptureAccess") && !code.contains("CGPreflightScreenCaptureAccess"))
    #expect(count(code, ".request(.screenRecording)") == 1)
    let capture = body(lines, "func capture(rid: String, for view: BoardSurface)").joined(separator: "\n")
    #expect(capture.contains(".request(.screenRecording)"))                         // tylko po `{shot:"capture"}` z gestem
    #expect(capture.contains("ModuleBoardController.shared.suspendForSystemSettings()"))   // K0-30: monit nie pod panelem
    #expect(!body(lines, "static func install()").joined().contains("request("))
    for needle in ["allowed: ps.status(.screenRecording).isAllowed", "askedBefore: ps.screenCapture() != .unknown",
                   "relaunchNeeded: ps.screenRelaunchNeeded"] {
      #expect(capture.contains(needle), "\(needle)")
    }
    // Kolejność w `capture`: widok → limit → bramka zgody → zrzut.
    let order = ["BoardBridge.shared.webView(view)", "throttle.allow(at: t0)", "ScreenShotGate.decide(", "ScreenShot.shoot("]
    let at = order.map { capture.range(of: $0)?.lowerBound }
    #expect(at.allSatisfy { $0 != nil }, "\(order)")
    if at.allSatisfy({ $0 != nil }) { #expect(at.map { $0! } == at.map { $0! }.sorted(), "kolejność \(order)") }
    // Bramka: restart (D1-40) przed zgodą, prośba tylko bez wcześniejszej prośby.
    let gate = body(lines, "static func decide(allowed: Bool, askedBefore: Bool, relaunchNeeded: Bool)")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    #expect(Array(gate.dropFirst().prefix(3)) == ["if relaunchNeeded { return .relaunch }", "if allowed { return .capture }",
                                                  "return askedBefore ? .denied : .request"])
  }

  @Test func odpowiedzIEwidencjaTylkoPrzezMost() {
    for needle in ["BoardBridge.shared.registerShot(name, author: view)", "ShotReply(rid: rid, result: r).script",
                   "BoardBridge.shared.send(", "BoardBridge.shared.webView(view) === web",
                   "ScreenShot.remove(name, directory: directory)", "final class ScreenShot: BoardShooter",
                   "BoardBridge.shared.shooter = shared"] {
      #expect(code.contains(needle), "\(needle)")
    }
    #expect(!code.contains("evaluateJavaScript") && !code.contains("__moShot"))   // literał JS składa `ShotReply`/`HostScript`
    // Rejestracja dopiero po sprawdzeniu, że widok-autor jest ten sam (inaczej plik bez właściciela do 24 h).
    // Najpierw żeton (wynik po limicie czasu nie odpowiada drugi raz i idzie do kosza), potem widok.
    let finish = body(lines, "private func finish(").joined(separator: "\n")
    let order = ["guard inFlight == token else", "ScreenShot.remove(name, directory: directory)", "inFlight = nil",
                 "BoardBridge.shared.webView(view) === web", "BoardBridge.shared.registerShot("]
    let at = order.map { finish.range(of: $0)?.lowerBound }
    #expect(at.allSatisfy { $0 != nil }, "\(order)")
    if at.allSatisfy({ $0 != nil }) { #expect(at.map { $0! } == at.map { $0! }.sorted(), "kolejność \(order)") }
    #expect(code.contains("static let captureTimeout: TimeInterval = 15"))
    #expect(code.contains("DispatchQueue.main.asyncAfter(deadline: .now() + ScreenShot.captureTimeout)"))
  }

  @Test func restartPoZgodzieD1_40() {
    for needle in ["Relaunch.now(reason: .screenRecording, askIfBusy: false)", "Relaunch.busyProbe", "snap.total == 0",
                   "Permissions.shared.markScreenRelaunchNeeded()", "L10n.busyDescription(s)",
                   "SCStreamError.Code.userDeclined.rawValue", "reply(rid, .failed(.relaunchNeeded), to: view, web: web)"] {
      #expect(code.contains(needle), "\(needle)")
    }
    #expect(count(code, "askRelaunch()") == 3)                                       // deklaracja + bramka + odmowa systemu
    #expect(count(code, "reply(rid, .failed(.relaunchNeeded), to: view, web: web)") == 2)   // bramka + odmowa systemu
    #expect(count(code, "reply(rid, .failed(.screenDenied), to: view, web: web)") == 2)     // prośba + odmowa
  }

  @Test func logBezNazwySciezkiMiniaturyIRid() {
    // Żadne wyrażenie `\(…)` w pliku (log i klasy `why`) nie niesie nazwy, ścieżki, katalogu, miniatury, `rid`
    // ani bajtów obrazu (K0-32, D1 §4.5: plik nie trafia do logów).
    let forbidden = ["name", "path", "dir", "directory", "tmp", "tmpName", "final", "thumb", "rid", "data", "jpeg", "image",
                     "shot", "web", "url"]
    var seen = 0
    for line in lines {
      for expr in interpolations(line) {
        seen += 1
        for ident in forbidden { #expect(!mentions(expr, ident), "\\(\(expr)) w: \(line.trimmingCharacters(in: .whitespaces))") }
      }
    }
    #expect(seen >= 10)                                                              // strażnik widzi interpolacje
    #expect(!code.contains("print(") && !code.contains("NSLog(") && !code.contains("os_log"))
  }

  @Test func mocoreBezAppKitIScreenCaptureKit() throws {
    let dir = ekranikRoot.appendingPathComponent("Sources/MOCore")
    let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    #expect(files.count >= 30)
    let bannedImport = try NSRegularExpression(pattern: #"^\s*(@_exported\s+)?import\s+(AppKit|Cocoa|ScreenCaptureKit|WebKit|SwiftUI)\b"#)
    for f in files {
      for line in codeLines(try String(contentsOf: f, encoding: .utf8)) {
        let ns = line as NSString
        #expect(bannedImport.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) == nil,
                "\(f.lastPathComponent): \(line)")
        for token in ["SCScreenshotManager", "SCShareableContent", "SCContentFilter", "CGRequestScreenCaptureAccess", "NSScreen"] {
          #expect(!line.contains(token), "\(f.lastPathComponent): \(token)")
        }
      }
    }
  }
}
