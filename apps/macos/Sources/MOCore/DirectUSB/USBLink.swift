// DirectUSB · wąski interfejs USB i błędy protokołu (D3 v2 §8.4, K0-35; WP2-18). Lustro warstwy `Backend`
// z `research/protocol/transport.py` i pętli zapisu `write_all` z `research/protocol/frame.py`.
// Implementacje: `IOUSBHostLink` w aplikacji (WP2-19, IOUSBHost, bez libusb) i `FakeUSBLink` (testy, bez USB).
// MOCore nie importuje IOKit: kody IOReturn są przepisane z IOKit/IOReturn.h, zgodność sprawdza DirectUSBStateTests.
// Błędy nigdy nie niosą treści transferu (wyzwania, odpowiedzi, ładunku) — tylko etap, długości i powody.
import Foundation

/// Urządzenie widziane w IORegistry, bez otwierania (`USBLink.enumerate`). WP2-11/WP2-19 odwzorowują je na
/// `DisplayDeviceInfo` z D3 §8.2 (`registryID`, `bcdDevice`, `locationID`).
public struct USBDeviceInfo: Equatable, Sendable {
  public let registryID: UInt64
  public let vid: UInt16
  public let pid: UInt16
  public let bcdDevice: UInt16
  public let locationID: UInt32

  public init(registryID: UInt64, vid: UInt16, pid: UInt16, bcdDevice: UInt16 = 0x0200, locationID: UInt32 = 0) {
    self.registryID = registryID
    self.vid = vid
    self.pid = pid
    self.bcdDevice = bcdDevice
    self.locationID = locationID
  }
}

/// Kody IOReturn używane przez automat (IOKit/IOReturn.h: `iokit_common_err(x)` = 0xE0000000 | x;
/// IOUSBHostFamilyDefinitions.h: `kUSBHostReturnPipeStalled` = 0xE0005000).
public enum IOReturnCode {
  public static let error = Int32(bitPattern: 0xE000_02BC)
  public static let noDevice = Int32(bitPattern: 0xE000_02C0)
  public static let notPrivileged = Int32(bitPattern: 0xE000_02C1)
  public static let exclusiveAccess = Int32(bitPattern: 0xE000_02C5)
  public static let ioError = Int32(bitPattern: 0xE000_02CA)
  public static let notOpen = Int32(bitPattern: 0xE000_02CD)
  public static let timeout = Int32(bitPattern: 0xE000_02D6)
  public static let offline = Int32(bitPattern: 0xE000_02D7)
  public static let notPermitted = Int32(bitPattern: 0xE000_02E2)
  public static let aborted = Int32(bitPattern: 0xE000_02EB)
  public static let notResponding = Int32(bitPattern: 0xE000_02ED)
  public static let pipeStalled = Int32(bitPattern: 0xE000_5000)
}

/// Operacja `USBLink` (pole błędu i dziennik wywołań atrapy).
public enum USBLinkOp: String, Sendable, CaseIterable {
  case enumerate, open, setConfiguration, claim, controlIn, bulkWrite, bulkRead, close
}

/// Błąd warstwy USB: operacja + kod IOReturn. Jedyny typ błędu, który rzuca `USBLink`.
public struct USBLinkError: Error, Equatable, Sendable, CustomStringConvertible {
  public let op: USBLinkOp
  public let code: Int32

  public init(_ op: USBLinkOp, _ code: Int32) {
    self.op = op
    self.code = code
  }

  public var isTimeout: Bool { code == IOReturnCode.timeout }
  /// Urządzenie zniknęło (odłączenie, uśpienie hosta): automat idzie do `absent`, bez prób odzysku (E10-lite).
  public var isGone: Bool { [IOReturnCode.noDevice, IOReturnCode.offline, IOReturnCode.notResponding].contains(code) }
  /// Interfejs ma innego właściciela → `busy` (D3 §8.4 pkt 2).
  public var isExclusive: Bool { code == IOReturnCode.exclusiveAccess }
  /// Brak uprawnień → `fault(.accessDenied)` od razu (ponowienie nic nie zmieni).
  public var isAccessDenied: Bool { code == IOReturnCode.notPrivileged || code == IOReturnCode.notPermitted }

  public var description: String { "usb.\(op.rawValue) " + String(format: "0x%08x", UInt32(bitPattern: code)) }
}

/// K0-35, D3 §8.4: cienka warstwa operacji USB. Rzuca wyłącznie `USBLinkError`, nie ponawia.
/// Celowo brak `reset`, `clearStall`, `abort` i dowolnego control OUT — żadnych resetów w ciemno (D3 §8.1).
/// Nie jest bezpieczna wątkowo: woła ją jeden właściciel (`DirectUSBSession`) z jednej kolejki.
public protocol USBLink: AnyObject {
  /// Pasywnie (IORegistry), bez otwierania urządzenia.
  func enumerate(vid: UInt16, pid: UInt16) -> [USBDeviceInfo]
  func open(_ device: USBDeviceInfo) throws
  func setConfiguration(_ value: UInt8) throws
  /// Zajęty interfejs → `USBLinkError(.claim, IOReturnCode.exclusiveAccess)`.
  func claim(interface: UInt8) throws
  func controlIn(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int, timeoutMs: Int) throws
    -> Data
  /// Liczba zapisanych bajtów (0…data.count); częściowy zapis nie jest błędem.
  func bulkWrite(endpoint: UInt8, _ data: Data, timeoutMs: Int) throws -> Int
  func bulkRead(endpoint: UInt8, length: Int, timeoutMs: Int) throws -> Data
  /// Idempotentne, nigdy nie rzuca (zwalnia interfejs i uchwyt).
  func close()
}

/// Błąd protokołu DirectUSB (lustro hierarchii `research/protocol/errors.py`). `stage` = etap jak `STAGES`
/// w `research/protocol/constants.py` (np. `auth1_read`, `frame_payload`).
public enum DirectUSBError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Błąd USB z etapem protokołu; `written` = bajty zapisane przed błędem (dolna granica przy timeoucie).
  case link(USBLinkError, stage: String, written: Int)
  /// Wyczerpany łączny budżet czasu etapu (deadline), bez błędu USB.
  case timeout(stage: String, written: Int)
  /// Zapis zwrócił 0 B: błąd, nigdy pętla (E-07…E-09).
  case zeroWrite(stage: String, written: Int)
  case shortResponse(stage: String, expected: Int, got: Int)
  /// Warstwa USB złamała kontrakt (zapis > kawałek, odczyt > długość).
  case backendContract(stage: String, detail: String)
  /// Parametry urządzenia poza profilem (media_format, rozmiar panelu).
  case params(String)
  /// Uwierzytelnienie: `RESPONSE_MISMATCH` (faza 1), `KEY_SIZE`.
  case auth(phase: Int, reason: String)
  /// Blok RSA typu 1 z fazy 2 (etap `auth2_verify`).
  case rsaBlock(RSABlockError.Reason)
  case header(String)
  /// Klatka odrzucona przed I/O (`EMPTY`, `TOO_LARGE`, `NO_SOI`, `NO_EOI`).
  case frame(String)
  case config(String)
  /// Czasownik niedozwolony w stanie (bez I/O).
  case state(verb: String, state: String)

  public var stage: String {
    switch self {
    case .link(_, let s, _), .timeout(let s, _), .zeroWrite(let s, _), .shortResponse(let s, _, _),
      .backendContract(let s, _):
      return s
    case .params: return "parameters"
    case .auth(let phase, _): return phase == 2 ? "auth2" : "auth1"
    case .rsaBlock: return "auth2_verify"
    case .header: return "frame_header"
    case .frame: return "frame_validate"
    case .config: return "config"
    case .state(let verb, _): return verb
    }
  }

  /// Przekroczony czas (USB albo budżet) → `fault(.timeout(stage))` po próbach odzysku.
  public var isTimeout: Bool {
    switch self {
    case .timeout: return true
    case .link(let e, _, _): return e.isTimeout
    default: return false
    }
  }

  public var description: String {
    switch self {
    case .link(let e, let s, let w): return "\(s): \(e) po \(w) B"
    case .timeout(let s, let w): return "\(s): przekroczony czas po \(w) B"
    case .zeroWrite(let s, let w): return "\(s): zapis 0 B po \(w) B"
    case .shortResponse(let s, let e, let g): return "\(s): krótka odpowiedź, oczekiwano \(e) B, przyszło \(g) B"
    case .backendContract(let s, let d): return "\(s): kontrakt warstwy USB: \(d)"
    case .params(let d): return "parameters: \(d)"
    case .auth(let p, let r): return "auth faza \(p): \(r)"
    case .rsaBlock(let r): return "auth2_verify: \(r.rawValue)"
    case .header(let d): return "nagłówek: \(d)"
    case .frame(let r): return "klatka: \(r)"
    case .config(let d): return "konfiguracja: \(d)"
    case .state(let v, let s): return "\(v) niedozwolone w stanie \(s)"
    }
  }
}

/// Zegar monotoniczny w sekundach (wstrzykiwany w testach).
public typealias DirectUSBClock = () -> Double

public enum DirectUSBClocks {
  public static let monotonic: DirectUSBClock = { ProcessInfo.processInfo.systemUptime }
}

/// Łączny budżet czasu etapu (lustro `Deadline` z `research/protocol/frame.py`).
public struct DirectUSBDeadline {
  let clock: DirectUSBClock
  let end: Double

  public init(clock: @escaping DirectUSBClock, budgetMs: Int) {
    self.clock = clock
    self.end = clock() + Double(budgetMs) / 1000
  }

  public func remainingMs() -> Double { (end - clock()) * 1000 }

  /// Limit jednej operacji: min(timeout, pozostało), zawsze ≥ 1 ms (0 w USB znaczy „bez końca”); nil = budżet wyczerpany.
  public func opTimeout(_ timeoutMs: Int) -> Int? {
    let left = remainingMs()
    guard left > 0 else { return nil }
    return max(1, Int(min(Double(timeoutMs), left).rounded(.up)))
  }
}

/// Zapis całości kawałkami (`write_all`): każda iteracja przesuwa pozycję o ≥ 1 B albo rzuca. Bez ponowień:
/// zapis 0 B → `zeroWrite`, błąd USB → `link` z `written` = pozycja, budżet → `timeout`. Zwraca liczbę zapisów.
@discardableResult
public func directUSBWriteAll(
  _ data: Data, chunk: Int, timeoutMs: Int, deadline: DirectUSBDeadline, stage: String,
  write: (Data, Int) throws -> Int
) throws -> Int {
  guard chunk >= 1 else { throw DirectUSBError.config("chunk=\(chunk)") }
  let bytes = [UInt8](data)
  var pos = 0
  var writes = 0
  while pos < bytes.count {
    guard let t = deadline.opTimeout(timeoutMs) else { throw DirectUSBError.timeout(stage: stage, written: pos) }
    let piece = Data(bytes[pos..<min(pos + chunk, bytes.count)])
    let n: Int
    do {
      n = try write(piece, t)
    } catch let e as USBLinkError {
      throw DirectUSBError.link(e, stage: stage, written: pos)
    }
    writes += 1
    guard n >= 0, n <= piece.count else {
      throw DirectUSBError.backendContract(stage: stage, detail: "zapis zwrócił \(n) B dla \(piece.count) B")
    }
    guard n > 0 else { throw DirectUSBError.zeroWrite(stage: stage, written: pos) }
    pos += n
  }
  return writes
}
