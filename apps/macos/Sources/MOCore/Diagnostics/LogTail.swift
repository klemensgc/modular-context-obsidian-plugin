// Dziennik plikowy aplikacji i ogon trzech logów do raportu (K0-32, K0-32b; D3 v2 §3.1 pkt 1, §6.2, §11.1; WP2-16).
//
// Zapis (`AppLogFile`): `moduleone-app.log` w katalogu logów (`DockPaths.logDir`: `~/Library/Logs/modular-context/`,
// przy `MC_DOCK_DIR` — ten katalog, jak logi demona), plik 0600, katalog zakładany jako 0700, rotacja prosta jak
// `DockLogger` demona (`logger.ts`): przy przekroczeniu 5 MB plik → `.1` (poprzedni `.1` znika), czyli najwyżej
// 2 × 5 MB. Linia = `<czas ISO 8601 UTC z ms> <komunikat>` — ten sam znacznik co `dockd.log`
// (`new Date().toISOString()`), więc ogon scala oba po czasie. Komunikat w jednej linii (`\n`/`\r` → „ ⏎ ”). Treść
// linii pochodzi wyłącznie z `log(…)` aplikacji — bez tekstu spod palca i tytułów okien z konstrukcji (strażnik
// K0-32/K0-32a w `scripts/testy.sh`); zapis niczego nie dokłada. Błąd zapisu wyłącza plik na 30 s (stderr działa dalej).
//
// Odczyt (`LogTail`): ostatnie linie `moduleone-app.log` (aplikacja), `dockd.log` (demon: zdarzenia, w tym ruch
// hooków — shim hooków sam nic nie loguje, fail-open bez stdout/stderr) i `dockd.stderr.log` (wyjście procesu demona
// pod nadzorcą) — każdy plik z ogonem `.1`, ostatnie `maxBytesPerFile` bajtów, scalone po znaczniku czasu, ostatnie
// 400 (D3 §6.2). Linie bez znacznika (np. ślad stosu w stderr) dziedziczą czas poprzedniej linii pliku; plik bez
// żadnego znacznika dostaje czas modyfikacji pliku. Ta sama linia demona w `dockd.log` i w `dockd.stderr.log`
// (lustro loggera) zostaje raz. Redakcja (`Redaction`) jest osobnym krokiem raportu (`ReportModel`).
import Foundation

// MARK: - format linii

public enum LogLineFormat {
  /// `2026-10-26T07:39:12.345Z` dla chwili `ms` (ms od epoki Uniksa), UTC — jak `Date.toISOString()` w node.
  public static func timestamp(ms: Double) -> String {
    let whole = floor(ms / 1000)
    var t = time_t(whole)
    var tm = tm()
    gmtime_r(&t, &tm)
    let milli = min(999, max(0, Int((ms - whole * 1000).rounded(.down))))
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", Int(tm.tm_year) + 1900, Int(tm.tm_mon) + 1, Int(tm.tm_mday),
                  Int(tm.tm_hour), Int(tm.tm_min), Int(tm.tm_sec), milli)
  }

  /// Jedna linia pliku: znacznik + komunikat w jednej linii.
  public static func line(ms: Double, message: String) -> String {
    let flat = message.replacingOccurrences(of: "\r\n", with: " ⏎ ").replacingOccurrences(of: "\n", with: " ⏎ ")
      .replacingOccurrences(of: "\r", with: " ⏎ ")
    return timestamp(ms: ms) + " " + flat + "\n"
  }

  /// Znacznik na początku linii (`YYYY-MM-DDTHH:MM:SS[.fff]Z`, opcjonalnie w nawiasach `[…]`) → (ms, reszta linii).
  public static func parse(_ line: Substring) -> (ms: Double, rest: Substring)? {
    var s = line
    var bracket = false
    if s.first == "[" { bracket = true; s = s.dropFirst() }
    let u = Array(s.utf8.prefix(32))
    func digits(_ from: Int, _ n: Int) -> Int? {
      guard from + n <= u.count else { return nil }
      var v = 0
      for i in from..<(from + n) {
        let c = u[i]
        guard c >= 0x30, c <= 0x39 else { return nil }
        v = v * 10 + Int(c - 0x30)
      }
      return v
    }
    func at(_ i: Int, _ c: UInt8) -> Bool { i < u.count && u[i] == c }
    guard let y = digits(0, 4), at(4, 0x2D), let mo = digits(5, 2), at(7, 0x2D), let d = digits(8, 2), at(10, 0x54),
          let h = digits(11, 2), at(13, 0x3A), let mi = digits(14, 2), at(16, 0x3A), let se = digits(17, 2),
          (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, se < 61 else { return nil }
    var i = 19
    var frac = 0.0
    if at(i, 0x2E) {
      i += 1
      var scale = 100.0
      while i < u.count, u[i] >= 0x30, u[i] <= 0x39 {
        frac += Double(u[i] - 0x30) * scale
        scale /= 10
        i += 1
      }
    }
    guard at(i, 0x5A) else { return nil }                          // tylko UTC („Z”), jak toISOString
    i += 1
    if bracket { guard at(i, 0x5D) else { return nil }; i += 1 }
    var tm = tm()
    tm.tm_year = Int32(y - 1900)
    tm.tm_mon = Int32(mo - 1)
    tm.tm_mday = Int32(d)
    tm.tm_hour = Int32(h)
    tm.tm_min = Int32(mi)
    tm.tm_sec = Int32(se)
    let secs = timegm(&tm)
    var rest = s.utf8.dropFirst(i)
    if rest.first == 0x20 { rest = rest.dropFirst() }
    return (Double(secs) * 1000 + frac, Substring(rest))
  }
}

// MARK: - zapis: moduleone-app.log

/// Plik dziennika aplikacji z prostą rotacją (K0-32b). Bezpieczny wątkowo (zamek), zapis synchroniczny przy każdej
/// linii — linia przed awarią procesu nie ginie w buforze.
public final class AppLogFile: @unchecked Sendable {
  /// Próg rotacji (jak `DockLogger`: 5 MB).
  public static let defaultMaxBytes = 5 * 1024 * 1024
  /// Po błędzie otwarcia albo zapisu plik jest pomijany przez tyle ms.
  static let retryAfterMs = 30_000.0

  public let path: String
  public let maxBytes: Int
  private let now: () -> Double
  private let lock = NSLock()
  private var fd: Int32 = -1
  private var size = 0
  private var disabledUntil = -Double.infinity

  /// `now` = ms od epoki Uniksa (testy podstawiają zegar).
  public init(path: String, maxBytes: Int = AppLogFile.defaultMaxBytes,
              now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
    self.path = path
    self.maxBytes = max(1024, maxBytes)
    self.now = now
  }

  deinit { if fd >= 0 { Darwin.close(fd) } }

  /// Ścieżka kopii po rotacji.
  public var rotatedPath: String { path + ".1" }

  /// Dopisuje linię `<czas> <komunikat>`. Zwraca false, gdy plik jest chwilowo niedostępny.
  @discardableResult
  public func write(_ message: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let t = now()
    guard t >= disabledUntil else { return false }
    let data = Array(LogLineFormat.line(ms: t, message: message).utf8)
    if fd < 0, !openFile() { disabledUntil = t + AppLogFile.retryAfterMs; return false }
    if size + data.count > maxBytes, size > 0 {
      Darwin.close(fd)
      fd = -1
      _ = rename(path, rotatedPath)
      guard openFile() else { disabledUntil = t + AppLogFile.retryAfterMs; return false }
    }
    let n = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    guard n == data.count else {
      Darwin.close(fd)
      fd = -1
      disabledUntil = t + AppLogFile.retryAfterMs
      return false
    }
    size += n
    return true
  }

  /// Zamknięcie deskryptora (następny zapis otworzy plik ponownie).
  public func close() {
    lock.lock()
    defer { lock.unlock() }
    if fd >= 0 { Darwin.close(fd) }
    fd = -1
  }

  private func openFile() -> Bool {
    let dir = (path as NSString).deletingLastPathComponent
    if !FileManager.default.fileExists(atPath: dir) {
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
    }
    let f = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard f >= 0 else { return false }
    var st = stat()
    guard fstat(f, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { Darwin.close(f); return false }
    _ = fchmod(f, 0o600)
    fd = f
    size = Int(st.st_size)
    return true
  }
}

// MARK: - odczyt: ogon trzech logów

/// Źródło linii w raporcie.
public enum LogSource: String, CaseIterable, Sendable {
  /// `moduleone-app.log`.
  case app
  /// `dockd.log`.
  case daemon = "dockd"
  /// `dockd.stderr.log` (stdout i stderr procesu demona).
  case daemonStderr = "dockd.stderr"
}

/// Linia logu z czasem (ms od epoki; nil = nieznany).
public struct LogLine: Equatable, Sendable {
  public var source: LogSource
  public var at: Double?
  /// Treść bez znacznika czasu.
  public var text: String

  public init(source: LogSource, at: Double?, text: String) {
    self.source = source
    self.at = at
    self.text = text
  }

  /// `2026-10-26T07:39:12.345Z [dockd] tekst` (bez znacznika: `-` w miejscu czasu).
  public var rendered: String {
    "\(at.map { LogLineFormat.timestamp(ms: $0) } ?? "-") [\(source.rawValue)] \(text)"
  }
}

public enum LogTail {
  /// Linie raportu (D3 v2 §6.2, K0-32).
  public static let defaultLimit = 400
  /// Ile ostatnich bajtów każdego logu czytać (z ogonem `.1`).
  public static let defaultMaxBytesPerFile = 512 * 1024
  /// Najdłuższa linia w raporcie (dłuższe przycięte ze znakiem „…”).
  public static let maxLineChars = 2000

  /// Tekst pliku → linie z czasem. Linie bez znacznika dziedziczą czas poprzedniej (początkowe — pierwszej
  /// ze znacznikiem); gdy w pliku nie ma żadnego znacznika — `fallbackAt` (czas modyfikacji pliku).
  public static func parse(_ text: String, source: LogSource, fallbackAt: Double? = nil) -> [LogLine] {
    var out: [LogLine] = []
    var last: Double?
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
      var line = raw
      if line.last == "\r" { line = line.dropLast() }
      if line.allSatisfy({ $0.isWhitespace }) { continue }
      if let (ms, rest) = LogLineFormat.parse(line) {
        if last == nil { for i in out.indices { out[i].at = ms } }
        last = ms
        out.append(LogLine(source: source, at: ms, text: clip(rest)))
      } else {
        out.append(LogLine(source: source, at: last, text: clip(line)))
      }
    }
    if last == nil { for i in out.indices { out[i].at = fallbackAt } }
    return out
  }

  static func clip(_ s: Substring) -> String {
    s.count > maxLineChars ? String(s.prefix(maxLineChars)) + "…" : String(s)
  }

  /// Scalenie po czasie (stabilnie: przy równym czasie kolejność źródeł z wejścia, potem kolejność w pliku), bez
  /// powtórzeń tej samej linii demona w `dockd.log` i `dockd.stderr.log`; ostatnie `limit` linii.
  public static func merge(_ sources: [[LogLine]], limit: Int = defaultLimit) -> [LogLine] {
    var all: [(key: Double, src: Int, seq: Int, line: LogLine)] = []
    for (si, lines) in sources.enumerated() {
      for (i, l) in lines.enumerated() { all.append((l.at ?? -Double.infinity, si, i, l)) }
    }
    all.sort { a, b in a.key != b.key ? a.key < b.key : a.src != b.src ? a.src < b.src : a.seq < b.seq }
    var seenDaemon = Set<String>()
    var out: [LogLine] = []
    for e in all {
      let l = e.line
      if l.source == .daemon || l.source == .daemonStderr, let at = l.at {
        let k = "\(at)\u{1F}\(l.text)"
        if seenDaemon.contains(k) { continue }
        seenDaemon.insert(k)
      }
      out.append(l)
    }
    return limit > 0 && out.count > limit ? Array(out.suffix(limit)) : out
  }

  /// Ostatnie `maxBytes` bajtów pliku razem z jego kopią `.1` (najpierw `.1`, potem bieżący); pierwsza, ucięta
  /// linia odrzucona. nil = żadnego z plików nie da się przeczytać.
  public static func readTail(path: String, maxBytes: Int = defaultMaxBytesPerFile) -> String? {
    let current = readLast(path: path, maxBytes: maxBytes)
    var data = current?.data ?? Data()
    var cut = current?.cut ?? false
    if data.count < maxBytes, let older = readLast(path: path + ".1", maxBytes: maxBytes - data.count) {
      var joined = older.data
      if !joined.isEmpty, joined.last != 0x0A { joined.append(0x0A) }
      data = joined + data
      cut = older.cut
    }
    guard current != nil || !data.isEmpty else { return nil }
    if cut, let nl = data.firstIndex(of: 0x0A) { data = data[(nl + 1)...] }
    return String(decoding: data, as: UTF8.self)
  }

  private static func readLast(path: String, maxBytes: Int) -> (data: Data, cut: Bool)? {
    guard maxBytes > 0, let h = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? h.close() }
    guard let end = try? h.seekToEnd() else { return nil }
    let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
    guard (try? h.seek(toOffset: start)) != nil, let d = try? h.readToEnd() else { return (Data(), start > 0) }
    return (d, start > 0)
  }

  /// Czas modyfikacji pliku (ms) albo nil.
  static func mtime(_ path: String) -> Double? {
    guard let d = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
    return d.timeIntervalSince1970 * 1000
  }

  /// Trzy logi (kolejność = pierwszeństwo przy równym czasie) → ostatnie `limit` linii po scaleniu.
  public static func tail(files: [(LogSource, String)], limit: Int = defaultLimit,
                          maxBytesPerFile: Int = defaultMaxBytesPerFile) -> [LogLine] {
    let parsed = files.map { src, path -> [LogLine] in
      guard let text = readTail(path: path, maxBytes: maxBytesPerFile) else { return [] }
      return parse(text, source: src, fallbackAt: mtime(path) ?? mtime(path + ".1"))
    }
    return merge(parsed, limit: limit)
  }
}
