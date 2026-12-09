// Protokół transportu obrazu na moduł (K0-35: `enumerate/open/authenticate/sendFrame/close/status`; D3 v2 §8.2;
// WP2-11). Backendy: `UsbDisplayCompat` (dzisiejszy tor: sterownik producenta + dodatkowy ekran macOS, ten pakiet)
// i `DirectUSBTransport` (IOUSBHost, WP2-19 — cienka powłoka nad `MOCore/DirectUSB/DirectUSBSession`). Wartości
// (`DisplayLinkState`, `DisplayDeviceInfo`, `DisplaySurface`, `DisplayTransportStatus`, `EncodedFrame`,
// `DisplayTransportError`) są w `MOCore/Display/DisplayLinkState.swift`, kolejność i wykluczanie się backendów
// w `MOCore/Display/CoordinatorPolicy.swift`; czasowniki woła wyłącznie `DisplayCoordinator` (jeden właściciel).
import Cocoa
import MOCore

/// K0-35. Wszystkie czasowniki i `onStateChange` na wątku głównym. Transport nie wie nic o agentach i nie dostaje
/// treści poza klatką; jego awaria nie zatrzymuje demona ani okna tablicy na Macu (D3 §8.1).
protocol DisplayTransport: AnyObject {
  var kind: DisplayTransportKind { get }
  /// Każda zmiana statusu (Compat: także ten sam stan przy zmianie ekranów — ramka mogła się zmienić).
  var onStateChange: ((DisplayTransportStatus) -> Void)? { get set }
  /// Pasywnie (IORegistry), bez otwierania urządzenia.
  func enumerate() -> [DisplayDeviceInfo]
  /// Przejęcie urządzenia. Compat: `ensureUsbDisplay` raz na otwarcie + czekanie na `NSScreen` modułu (stan
  /// asynchronicznie przez `onStateChange`); DirectUSB: D3 §8.4 kroki 1–3 (wyłączność, `setConfiguration(1)`,
  /// `claim(0)`, parametry 160 B).
  func open(_ device: DisplayDeviceInfo) throws
  /// Compat: nic; DirectUSB: AUTH_DEV/AUTH_HOST (D3 §8.4 krok 4).
  func authenticate() throws
  /// Compat: `DisplayTransportError.unsupported` (powierzchnią jest `NSScreen`); DirectUSB: nagłówek 20 B + JPEG.
  func sendFrame(_ frame: EncodedFrame) throws
  /// Zwolnienie urządzenia: idempotentne, nigdy nie rzuca; po powrocie urządzenie jest zwolnione.
  func close()
  func status() -> DisplayTransportStatus
}

extension DisplaySurface {
  /// Ekran macOS powierzchni `.screen(id)` (Compat), nil dla innych albo gdy ekranu już nie ma.
  var nsScreen: NSScreen? {
    guard case let .screen(id) = self else { return nil }
    return NSScreen.screens.first { ModuleScreen.displayID($0) == id }
  }
}
