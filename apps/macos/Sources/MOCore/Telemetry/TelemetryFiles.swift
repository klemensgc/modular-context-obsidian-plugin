// Pliki telemetrii widziane z aplikacji — lustro `core/packages/daemon/src/telemetry/state.ts` i `safe-io.ts`:
// katalog `~/.modular-context/telemetry` (0700), przy `MC_DOCK_DIR` `<dir>/telemetry`. Pliki są niezaufane, więc:
//   · plik blokady i `enabled:false` w pliku stanu tylko wyłączają; `enabled:false` zdejmuje z pliku wyłącznie gest
//     „włącz” w Ustawieniach (`clearOff`), i tylko to wyłączenie, które człowiek widział (`offId`: identyfikator
//     zapisany przez usługę albo aplikację przy każdym wyłączeniu, które zobaczyła);
//   · plik stanu trzyma też „informacja pokazana” (`noticeShown`, `noticeVersion`) i każde wyłączenie zapisane przez
//     aplikację (`writeOff`), więc żadne z nich nie zależy od pęku kluczy. „Informacja pokazana” z pliku liczy się
//     tylko wtedy, gdy nic nie wyłącza (raporty są domyślnie włączone po pokazaniu informacji);
//   · odczyt bez podążania za dowiązaniem, bez czekania na potok nazwany i z limitem rozmiaru przed odczytem;
//   · dopisanie wiersza do kolejki tylko do zwykłego pliku (`O_APPEND`, 0600) w katalogu otwartym bez podążania za
//     dowiązaniem: dowiązanie pod nazwą katalogu albo pliku = nic nie zapisane i nic nie zmienione.
// Aplikacja nigdy nie tworzy identyfikatora instalacji (robi to wyłącznie usługa przy otwartej bramce).
import Darwin
import Foundation

/// Plik stanu instalatora po odczycie (tylko ograniczenia i to, co instalator pokazał).
public struct TelemetryFileState: Equatable, Sendable {
  public var off: Bool
  /// `enabled: true` zapisane w pliku (liczy się raz, przy pierwszym starcie aplikacji).
  public var enabledTrue: Bool
  /// `installer` albo `app`; inne wartości = nil.
  public var noticeShown: String?
  public var noticeVersion: Int?
  /// Identyfikator wyłączenia (32 znaki szesnastkowe), tylko przy `enabled:false`; nil = brak albo zły kształt.
  public var offId: String? = nil

  public static let empty = TelemetryFileState(off: false, enabledTrue: false, noticeShown: nil, noticeVersion: nil)

  /// Informacja pokazana (przez instalator albo aplikację) w wersji nie starszej niż wymagana.
  public func noticeSeen(required: Int = TelemetrySchema.noticeVersion) -> Bool {
    noticeShown != nil && (noticeVersion ?? 0) >= required
  }

  private static let offIdPattern = try! NSRegularExpression(pattern: "^[0-9a-f]{32}$")

  /// Identyfikator wyłączenia w ścisłym kształcie albo nil.
  public static func offId(_ v: Any?) -> String? {
    guard let s = v as? String, s.utf16.count == 32,
          offIdPattern.firstMatch(in: s, range: NSRange(location: 0, length: 32)) != nil else { return nil }
    return s
  }
}

public struct TelemetryFiles: Equatable, Sendable {
  public let dir: String

  public init(dir: String) { self.dir = dir }

  /// Katalog z `DockPaths` (ten sam wybór co w usłudze: własny katalog = `<dir>/telemetry`).
  public init(paths: DockPaths) {
    dir = paths.custom ? DockPaths.join(paths.dir, "telemetry") : DockPaths.join(paths.home, ".modular-context", "telemetry")
  }

  public var state: String { DockPaths.join(dir, "state.json") }
  public var lock: String { DockPaths.join(dir, "disabled") }
  public var installId: String { DockPaths.join(dir, "install-id") }
  public var outbox: String { DockPaths.join(dir, "outbox.jsonl") }

  public static let stateMaxBytes = 4096
  /// Największy wiersz kolejki (jak `maxLineBytes` w usłudze).
  public static let lineMaxBytes = 128 * 1024

  /// Plik blokady: cokolwiek pod tą nazwą (także dowiązanie) = wyłączone; błąd odczytu też.
  public func lockPresent() -> Bool {
    var st = stat()
    if lstat(lock, &st) == 0 { return true }
    return errno != ENOENT
  }

  public func readState() -> TelemetryFileState {
    guard let data = TelemetryFiles.readRegular(state, max: TelemetryFiles.stateMaxBytes),
          let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .empty }
    let enabled = TelemetryFiles.strictBool(o["enabled"])
    let notice = (o["noticeShown"] as? String).flatMap { ["installer", "app"].contains($0) ? $0 : nil }
    var version: Int?
    if let n = o["noticeVersion"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue == n.doubleValue.rounded(),
       n.doubleValue >= 0, n.doubleValue < 1_000_000 { version = n.intValue }
    return TelemetryFileState(off: enabled == false, enabledTrue: enabled == true, noticeShown: notice, noticeVersion: version,
                              offId: enabled == false ? TelemetryFileState.offId(o["offId"]) : nil)
  }

  /// Wartość logiczna JSON-a, ściśle: `true`/`false`, nigdy liczba ani napis (`1`, `"true"`) = nil.
  public static func strictBool(_ v: Any?) -> Bool? {
    guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }

  /// Treść zwykłego pliku albo nil (brak, dowiązanie, katalog, potok, urządzenie, plik większy niż `max`).
  static func readRegular(_ path: String, max: Int) -> Data? {
    guard let fd = openRegular(path, max: max) else { return nil }
    defer { close(fd) }
    return readAll(fd, max: max)
  }

  /// Deskryptor zwykłego pliku nie większego niż `max` albo nil. `O_NONBLOCK`: potok nazwany pod tą nazwą nie wiesza
  /// otwarcia w oczekiwaniu na piszącego; rozmiar sprawdzany przed jakimkolwiek odczytem. Deskryptor zamyka wołający.
  static func openRegular(_ path: String, max: Int) -> Int32? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= off_t(max) else { close(fd); return nil }
    return fd
  }

  /// Całość z deskryptora albo nil, gdy przyszło więcej niż `max` bajtów (plik urósł po sprawdzeniu rozmiaru) lub
  /// odczyt się nie udał.
  static func readAll(_ fd: Int32, max: Int) -> Data? {
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = read(fd, &buf, buf.count)
      if n < 0 { return nil }
      if n == 0 { break }
      out.append(contentsOf: buf[0..<n])
      if out.count > max { return nil }
    }
    return out
  }

  /// Gest „włącz” w Settings › About: usuwa `enabled:false` z pliku stanu, `noticeShown` i `noticeVersion` zostają.
  /// Usuwa wyłącznie wyłączenie o identyfikatorze `expectedOffId` (tym, które człowiek widział); inne = false.
  /// Plik bez tego pola niczego nie włącza (włącza wyłącznie ramka aplikacji), a usługa czyta `enabled:false` przy
  /// każdej decyzji, więc bez tego gest nie otworzyłby bramki. Woła to wyłącznie `TelemetryClient.setByGesture(true)`.
  /// Katalog bez podążania za dowiązaniem; nowa treść przez świeży plik tymczasowy (`O_CREAT | O_EXCL | O_NOFOLLOW`)
  /// i zmianę nazwy w obrębie tego samego katalogu. true = w pliku nie ma już `enabled:false` (także gdy nie było).
  @discardableResult public func clearOff(expectedOffId: String?) -> Bool {
    clearOff(expectedOffId: expectedOffId, tmpName: "state.json.\(UUID().uuidString).tmp")
  }

  func clearOff(expectedOffId: String?, tmpName: String) -> Bool {
    let cur = readState()
    guard cur.off else { return true }
    guard cur.offId == expectedOffId else { return false }
    var next: [String: Any] = [:]
    if let n = cur.noticeShown { next["noticeShown"] = n }
    if let v = cur.noticeVersion { next["noticeVersion"] = v }
    return replaceState(next, tmpName: tmpName, createDir: false)
  }

  /// Wyłączenie zapisane przez aplikację (gest „wyłącz” albo wyłączenie widziane i zapisane w pęku): `enabled:false`
  /// z identyfikatorem tego wyłączenia, informacja o pokazaniu zostaje. Dzięki temu wyłączenie nie zależy od pęku
  /// kluczy (pęk nieczytelny albo pusty go nie gubi). Plik, który już mówi `enabled:false`, zostaje bez zmian.
  /// true = w pliku jest `enabled:false`.
  @discardableResult public func writeOff(offId: String) -> Bool {
    writeOff(offId: offId, tmpName: "state.json.\(UUID().uuidString).tmp")
  }

  func writeOff(offId: String, tmpName: String) -> Bool {
    let cur = readState()
    guard !cur.off else { return true }
    guard let id = TelemetryFileState.offId(offId) else { return false }
    var next: [String: Any] = ["enabled": false, "offId": id]
    if let n = cur.noticeShown { next["noticeShown"] = n }
    if let v = cur.noticeVersion { next["noticeVersion"] = v }
    return replaceState(next, tmpName: tmpName, createDir: true)
  }

  /// Informacja o raportach pokazana w aplikacji: `noticeShown` (`app`, chyba że instalator zapisał już swoje)
  /// i wersja informacji, bez ruszania wyłączenia (`enabled:false` z identyfikatorem zostaje). Zapis „informacja
  /// pokazana” nie zależy przez to od pęku kluczy. Sam ten zapis niczego nie włącza: wyłączenie z dowolnego źródła
  /// wygrywa. true = zapisane (albo plik już mówi to samo).
  @discardableResult public func markNoticeShown(version: Int) -> Bool {
    markNoticeShown(version: version, tmpName: "state.json.\(UUID().uuidString).tmp")
  }

  func markNoticeShown(version: Int, tmpName: String) -> Bool {
    let cur = readState()
    if cur.noticeShown != nil, (cur.noticeVersion ?? 0) >= version { return true }
    var next: [String: Any] = ["noticeShown": cur.noticeShown ?? "app", "noticeVersion": max(cur.noticeVersion ?? 0, version)]
    if cur.off {
      next["enabled"] = false
      if let id = cur.offId { next["offId"] = id }
    } else if cur.enabledTrue {
      next["enabled"] = true
    }
    return replaceState(next, tmpName: tmpName, createDir: true)
  }

  /// Nowa treść pliku stanu: katalog bez podążania za dowiązaniem, świeży plik tymczasowy
  /// (`O_CREAT | O_EXCL | O_NOFOLLOW`) i zmiana nazwy w obrębie tego samego katalogu. Dowiązanie pod nazwą katalogu =
  /// nic nie zapisane.
  private func replaceState(_ next: [String: Any], tmpName: String, createDir: Bool) -> Bool {
    guard !tmpName.isEmpty, !tmpName.contains("/") else { return false }
    if createDir {
      do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      } catch { return false }
    }
    let dfd = open(dir, O_RDONLY | O_NOFOLLOW | O_DIRECTORY)
    guard dfd >= 0 else { return false }
    defer { close(dfd) }
    if createDir { _ = fchmod(dfd, 0o700) }
    guard var bytes = try? JSONSerialization.data(withJSONObject: next, options: [.sortedKeys]) else { return false }
    bytes.append(0x0A)
    let fd = openat(dfd, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { return false }
    let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    close(fd)
    guard written == bytes.count, renameat(dfd, tmpName, dfd, "state.json") == 0 else {
      _ = unlinkat(dfd, tmpName, 0)
      return false
    }
    return true
  }

  /// Dopisanie jednej linii (bez `\n` w środku) do kolejki. false = nic nie zapisano.
  @discardableResult public func appendOutbox(_ line: Data) -> Bool {
    guard !line.isEmpty, line.count <= TelemetryFiles.lineMaxBytes, !line.contains(0x0A), !line.contains(0x0D) else { return false }
    do {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch { return false }
    // Katalog bez podążania za dowiązaniem; prawa i plik kolejki przez jego deskryptor, więc podmieniony katalog
    // (dowiązanie do cudzego) nie dostaje ani zmiany praw, ani wiersza.
    let dfd = open(dir, O_RDONLY | O_NOFOLLOW)
    guard dfd >= 0 else { return false }
    defer { close(dfd) }
    _ = fchmod(dfd, 0o700)
    let fd = openat(dfd, "outbox.jsonl", O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
    var bytes = line
    bytes.append(0x0A)
    let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    return written == bytes.count
  }
}

/// Wyłączniki ze zmiennych środowiskowych (te same reguły co `envVarOff` w usłudze). Żadna wartość niczego nie włącza.
public enum TelemetryEnv {
  public static let names = ["MO_TELEMETRY", "MODULAROS_TELEMETRY_DISABLED", "DO_NOT_TRACK"]

  public static func off(_ name: String, _ raw: String?) -> Bool {
    let v = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if name == "MO_TELEMETRY" { return ["0", "false", "off", "no", "disabled"].contains(v) }
    return !v.isEmpty && v != "0" && v != "false"
  }

  /// Pierwsza zmienna, która wyłącza, albo nil.
  public static func off(_ env: [String: String]) -> String? {
    names.first { off($0, env[$0]) }
  }

  /// Zmienne widziane przez aplikację: wartość wyłączająca z procesu wygrywa; inaczej wartość z powłoki logowania
  /// (aplikacja uruchomiona z Findera nie dziedziczy zmiennych z powłoki).
  public static func merged(process: [String: String], login: [String: String]) -> [String: String] {
    var env: [String: String] = [:]
    for n in names {
      if off(n, process[n]) { env[n] = process[n] } else if let v = login[n] { env[n] = v }
    }
    return env
  }
}
