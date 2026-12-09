// Typy transportu obrazu wspólne dla obu backendów (D3 v2 §8.2, K0-35, K0-35b; WP2-11): rodzaj backendu, stany
// cyklu życia połączenia (Absent … Fault), przyczyny `fault`, opis urządzenia z IORegistry, powierzchnia tablicy,
// status transportu, klatka do wysłania i błędy czasowników. Protokół `DisplayTransport` (czasowniki K0-35) żyje
// w celu aplikacji (`moduleONE/Display/DisplayTransport.swift`); tu tylko wartości, żeby kolejność i wybór
// (`CoordinatorPolicy`) oraz reguła Compat (`CompatLinkRule`) dały się testować bez AppKit i IOKit.
//
// K0-35b: `DirectUSBState`/`DirectUSBFault`/`USBDeviceInfo` z WP2-18 odwzorowują się tu 1:1 (te same przypadki
// i ładunki) — `DisplayLinkState(_:)`, `DisplayFault(_:)`, `DisplayDeviceInfo(_:)`; WP2-19 woła je w
// `DirectUSBTransport`. Rozmiary w pikselach jako `PixelSize` (z `DirectUSB/DeviceParams.swift`, liczby całkowite:
// panel ma być dokładnie 720 × 720), w punktach ekranu jako `CGSize`.
import CoreGraphics
import Foundation

// MARK: - rodzaj backendu

/// Backend obrazu na module (D3 §8.2). Flaga `display.backend` (`DisplayBackend`, D3 §9.1) wybiera jeden z nich.
public enum DisplayTransportKind: String, Codable, Sendable, CaseIterable {
  /// Sterownik producenta UsbDisplay + dodatkowy ekran macOS (dzisiejszy tor).
  case usbDisplayCompat
  /// Własny transport: JPEG 720 × 720 przez IOUSBHost (WP2-19/20).
  case directUSB

  public init(_ backend: DisplayBackend) {
    switch backend {
    case .compat: self = .usbDisplayCompat
    case .direct: self = .directUSB
    }
  }

  public var backend: DisplayBackend {
    switch self {
    case .usbDisplayCompat: return .compat
    case .directUSB: return .direct
    }
  }

  /// Nazwa w dzienniku (`compat`/`direct`, jak wartość flagi).
  public var logName: String { backend.rawValue }
}

// MARK: - stany i przyczyny

/// Przyczyna `fault` (D3 §8.2). Po `fault` koordynator nie ponawia sam — tylko jawne `retry()` (D3 §8.1); Compat
/// wychodzi z przyczyn obserwacyjnych (`driverMissing`, `driverOutdated`, `screenMissing`) sam, gdy zmieni się
/// to, co obserwuje (sterownik doinstalowany, ekran się pojawił) — bez restartów i resetów.
public enum DisplayFault: Equatable, Sendable, CustomStringConvertible {
  case driverMissing
  case driverOutdated(found: String, need: String)
  /// Compat: urządzenie USB i UsbDisplay są, ekranu modułu brak od `seconds` s.
  case screenMissing(seconds: Int)
  /// Kod IOReturn (DirectUSB).
  case accessDenied(code: Int32)
  case protocolError(String)
  case timeout(stage: String)
  case unknown(String)

  /// Klasa do dziennika i Stanu (bez treści: etap, kod, wersje).
  public var description: String {
    switch self {
    case .driverMissing: return "driverMissing"
    case let .driverOutdated(f, n): return "driverOutdated(\(f) < \(n))"
    case let .screenMissing(s): return "screenMissing(\(s) s)"
    case let .accessDenied(c): return "accessDenied(" + String(format: "0x%08x", UInt32(bitPattern: c)) + ")"
    case let .protocolError(d): return "protocolError(\(d))"
    case let .timeout(s): return "timeout(\(s))"
    case let .unknown(d): return "unknown(\(d))"
    }
  }

  /// Brak albo przestarzały sterownik — wiersz menu „Moduł: brak sterownika — napraw…” (D3 §3.2).
  public var isDriver: Bool {
    switch self {
    case .driverMissing, .driverOutdated: return true
    default: return false
    }
  }
}

/// Stany cyklu życia połączenia, wspólne dla obu backendów (D3 §8.2).
public enum DisplayLinkState: Equatable, Sendable, CustomStringConvertible {
  case absent, detected
  /// `owner`: „UsbDisplay”, „Ekranik (stary)”, „nieznany”.
  case busy(owner: String)
  case claimed, authenticated, streaming
  /// ≤ 3 próby, nowy uchwyt + nowe uwierzytelnienie (DirectUSB).
  case recovering(attempt: Int)
  /// Tylko jawne `retry()`.
  case fault(DisplayFault)

  public var description: String {
    switch self {
    case .absent: return "absent"
    case .detected: return "detected"
    case let .busy(o): return "busy(\(o))"
    case .claimed: return "claimed"
    case .authenticated: return "authenticated"
    case .streaming: return "streaming"
    case let .recovering(n): return "recovering(\(n))"
    case let .fault(f): return "fault(\(f))"
    }
  }

  /// `retry()` dozwolone wyłącznie z `fault` i `busy` (D3 §8.2).
  public var isRetryable: Bool {
    switch self {
    case .fault, .busy: return true
    default: return false
    }
  }

  public var isFault: Bool {
    if case .fault = self { return true }
    return false
  }
}

// MARK: - K0-35b: odwzorowanie automatu DirectUSB (WP2-18)

extension DisplayFault {
  /// `DirectUSBFault` jest podzbiorem `DisplayFault` (te same przypadki i ładunki).
  public init(_ f: DirectUSBFault) {
    switch f {
    case let .accessDenied(code): self = .accessDenied(code: code)
    case let .protocolError(d): self = .protocolError(d)
    case let .timeout(stage): self = .timeout(stage: stage)
    case let .unknown(d): self = .unknown(d)
    }
  }
}

extension DisplayLinkState {
  /// `DirectUSBState` → `DisplayLinkState` 1:1 (K0-35b; WP2-19 w `DirectUSBTransport.onStateChange`).
  public init(_ s: DirectUSBState) {
    switch s {
    case .absent: self = .absent
    case .detected: self = .detected
    case let .busy(owner): self = .busy(owner: owner)
    case .claimed: self = .claimed
    case .authenticated: self = .authenticated
    case .streaming: self = .streaming
    case let .recovering(n): self = .recovering(attempt: n)
    case let .fault(f): self = .fault(DisplayFault(f))
    }
  }
}

// MARK: - urządzenie i powierzchnia

/// Urządzenie modułu widziane w IORegistry, bez otwierania (D3 §8.2). `registryID == 0` = urządzenie znane tylko
/// z zapasowego sygnału (HID przycisku albo nieuzbrojone powiadomienia IORegistry, `ModuleDevice`).
public struct DisplayDeviceInfo: Equatable, Hashable, Sendable, CustomStringConvertible {
  public let registryID: UInt64
  public let bcdDevice: UInt16
  public let locationID: UInt32

  public init(registryID: UInt64, bcdDevice: UInt16, locationID: UInt32) {
    self.registryID = registryID
    self.bcdDevice = bcdDevice
    self.locationID = locationID
  }

  /// K0-35b: `USBDeviceInfo` (WP2-18) → `DisplayDeviceInfo` (vid/pid są stałą profilu, nie polem urządzenia).
  public init(_ d: USBDeviceInfo) {
    self.init(registryID: d.registryID, bcdDevice: d.bcdDevice, locationID: d.locationID)
  }

  /// K0-35b w drugą stronę: dla `USBLink.open` w WP2-19 (vid/pid z `DeviceProfile`).
  public func usbDeviceInfo(profile: DeviceProfile = .moduleONE) -> USBDeviceInfo {
    USBDeviceInfo(registryID: registryID, vid: profile.vid, pid: profile.pid, bcdDevice: bcdDevice, locationID: locationID)
  }

  /// Do dziennika: identyfikatory rejestru (nie są danymi użytkownika).
  public var description: String {
    "id=0x" + String(registryID, radix: 16) + String(format: " loc=0x%08x bcd=0x%04x", locationID, bcdDevice)
  }
}

/// Gdzie jest tablica modułu (D3 §8.2): brak, ekran macOS (Compat, 800 × 800 pt) albo okno poza ekranami
/// (DirectUSB, render dokładnie 720 × 720 px, WP2-20).
public enum DisplaySurface: Equatable, Sendable {
  case none
  case screen(CGDirectDisplayID)
  case offscreen(pixels: PixelSize)
}

/// Status transportu (D3 §8.2): stan, powierzchnia i diagnostyka dla Stanu (klasy, wersje, rozmiary — bez treści).
public struct DisplayTransportStatus: Equatable, Sendable {
  public var state: DisplayLinkState
  public var surface: DisplaySurface
  public var diagnostics: [String: String]

  public init(state: DisplayLinkState, surface: DisplaySurface = .none, diagnostics: [String: String] = [:]) {
    self.state = state
    self.surface = surface
    self.diagnostics = diagnostics
  }

  /// Transport bez urządzenia (przed `open`, po `close`).
  public static let idle = DisplayTransportStatus(state: .absent)
}

// MARK: - klatka i błędy czasowników

/// Klatka dla `sendFrame` (DirectUSB; Compat nie wysyła klatek — powierzchnią jest `NSScreen`). Walidację JPEG
/// (baseline, 4:2:0, dokładnie 720 × 720) robi `JPEGEncoder` w WP2-20, a `sendFrame` sprawdza ją asercją (K0-35b).
public struct EncodedFrame: Equatable, Sendable {
  public let jpeg: Data
  public let pixels: PixelSize

  public init(jpeg: Data, pixels: PixelSize) {
    self.jpeg = jpeg
    self.pixels = pixels
  }
}

/// Błąd czasownika `DisplayTransport` (rzucają `open`, `authenticate`, `sendFrame`; `close` nigdy).
public enum DisplayTransportError: Error, Equatable, Sendable, CustomStringConvertible {
  /// Czasownik nie dotyczy backendu (np. `sendFrame` w Compat).
  case unsupported(String)
  /// Backend nie jest wkompilowany albo zarejestrowany (DirectUSB przed WP2-19).
  case unavailable(DisplayTransportKind)
  /// Czasownik przed `open` albo po `close`.
  case notOpen(String)
  /// Błąd z przyczyną dla automatu.
  case failed(DisplayFault)

  /// Przyczyna `fault`, którą koordynator ustawia po nieudanym `open`/`authenticate`.
  public var fault: DisplayFault {
    switch self {
    case let .failed(f): return f
    case let .unsupported(v): return .unknown("unsupported:\(v)")
    case let .unavailable(k): return .unknown("unavailable:\(k.logName)")
    case let .notOpen(v): return .unknown("notOpen:\(v)")
    }
  }

  public var description: String {
    switch self {
    case let .unsupported(v): return "\(v) nie dotyczy tego backendu"
    case let .unavailable(k): return "backend \(k.logName) niedostępny"
    case let .notOpen(v): return "\(v) bez open"
    case let .failed(f): return "fault \(f)"
    }
  }
}

// MARK: - reguła Compat (D3 §8.3)

/// Stan backendu `UsbDisplayCompat` jako czysta funkcja obserwacji (D3 §8.3). Kolejność reguł:
///   1. transport nie jest właścicielem urządzenia (przed `open`, po `close`) albo brak USB 0x33C3:0x0E05 → `absent`
///      (niezależnie od ekranów, §10, K0-30);
///   2. jest ekran modułu (`ModuleScreen.current()`) → `streaming`, powierzchnia `.screen(id)` — pierwszeństwo przed
///      przyczynami sterownika, bo dziś tablica stoi na każdym ekranie modułu („Compat bez zmian zachowania”);
///      `streaming` w Compat nie dowodzi obrazu (§3.6, dowód: `ViewerLease`);
///   3. sterownik `notInstalled` → `fault(.driverMissing)`, `outdated` → `fault(.driverOutdated)`;
///   4. „USB jest, ekranu brak” dłużej niż 20 s → `fault(.screenMissing(20))`;
///   5. inaczej `detected` (UsbDisplay uruchomiony przez `ensureUsbDisplay` raz na podłączenie, czekanie na ekran).
/// Przyczyny 3–4 są obserwacyjne: znikają same, gdy zmieni się wejście (bez restartów).
public enum CompatLinkRule {
  /// D3 §8.3: `detected` dłużej niż 20 s bez ekranu.
  public static let screenMissingSeconds = 20

  public struct Inputs: Equatable, Sendable {
    /// Transport jest właścicielem urządzenia (`open` bez późniejszego `close`).
    public var opened: Bool
    /// USB 0x33C3:0x0E05 obecne (IORegistry albo zapasowy HID; nieznane liczy się jak obecne).
    public var usbPresent: Bool
    public var driver: UsbDisplayDriverState
    /// Wersja pkg z `UsbDisplay.json` (nil w buildzie bez zasobów).
    public var expectedDriverVersion: String?
    /// Ekran modułu (`CGDirectDisplayID`), nil = brak.
    public var screen: CGDirectDisplayID?
    /// Ile sekund trwa „USB jest, ekranu brak” (nil = nie dotyczy).
    public var noScreenFor: Double?

    public init(
      opened: Bool, usbPresent: Bool, driver: UsbDisplayDriverState, expectedDriverVersion: String? = nil,
      screen: CGDirectDisplayID? = nil, noScreenFor: Double? = nil
    ) {
      self.opened = opened
      self.usbPresent = usbPresent
      self.driver = driver
      self.expectedDriverVersion = expectedDriverVersion
      self.screen = screen
      self.noScreenFor = noScreenFor
    }
  }

  /// Czy wejścia są w położeniu „USB jest, ekranu brak, sterownik jest” (wtedy biegnie licznik 20 s).
  public static func waitsForScreen(_ i: Inputs) -> Bool {
    i.opened && i.usbPresent && i.screen == nil && !i.driver.needsInstall
  }

  public static func state(_ i: Inputs) -> DisplayLinkState {
    guard i.opened, i.usbPresent else { return .absent }
    if i.screen != nil { return .streaming }
    switch i.driver {
    case .notInstalled: return .fault(.driverMissing)
    case let .outdated(found): return .fault(.driverOutdated(found: found ?? "?", need: i.expectedDriverVersion ?? "?"))
    case .installed, .running: break
    }
    if let t = i.noScreenFor, t >= Double(screenMissingSeconds) { return .fault(.screenMissing(seconds: screenMissingSeconds)) }
    return .detected
  }

  /// Stan + powierzchnia (ekran tylko przy `streaming`).
  public static func status(_ i: Inputs, diagnostics: [String: String] = [:]) -> DisplayTransportStatus {
    let s = state(i)
    let surface: DisplaySurface = (s == .streaming ? i.screen.map { .screen($0) } : nil) ?? .none
    return DisplayTransportStatus(state: s, surface: surface, diagnostics: diagnostics)
  }
}

// MARK: - wiersz modułu w menu statusu (D3 §3.2)

/// Co pokazuje wiersz modułu w menu paska stanu (D3 §3.2; odwzorowanie na `StatusMenu.ModuleRow` w aplikacji).
/// `imageProof` = dowód obrazu (K0-31: dotyk w ostatnich 30 min albo „Widzę tablicę”; `ViewerLease` w WP2-08).
public enum DisplayIndicator: Equatable, Sendable, CaseIterable {
  /// „Moduł: obraz OK (UsbDisplay)”.
  case okCompat
  /// „Moduł: obraz OK (USB)”.
  case okDirect
  /// „Moduł: obraz niepotwierdzony”.
  case unconfirmed
  /// „Moduł: niepodłączony”.
  case absent
  /// „Moduł: brak sterownika — napraw…”.
  case noDriver

  public static func of(kind: DisplayTransportKind?, state: DisplayLinkState, imageProof: Bool) -> DisplayIndicator {
    guard let kind else { return .absent }
    switch state {
    case .absent: return .absent
    case let .fault(f) where f.isDriver: return .noDriver
    case .streaming: return imageProof ? (kind == .directUSB ? .okDirect : .okCompat) : .unconfirmed
    default: return .unconfirmed
    }
  }
}
