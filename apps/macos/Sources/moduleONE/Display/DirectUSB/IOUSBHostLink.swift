// DirectUSB · `USBLink` przez IOUSBHost (WP2-19; D3 v2 §8.4, K0-35; bez libusb). Profil z E03/E04: urządzenie
// 33c3:0e05, `IOUSBHostInterface@0` (vendor 0xFF) z bulk OUT 0x01 / IN 0x81 (512 B) jako bezpośrednie dziecko
// `IOUSBHostDevice` w płaszczyźnie IOService (zapis `ioreg` z E03), iface 1 = HID przycisku (zostaje przy swoim
// sterowniku). Wszystkie operacje synchroniczne, z limitem czasu, na kolejce sesji `DirectUSBDriver` (ten typ nie
// jest bezpieczny wątkowo); `devices(vid:pid:)` jest bezstanowe (sam odczyt rejestru) i wolno je wołać z każdego
// wątku. Kody IOReturn z `IOUSBHostErrorDomain` („Error codes are IOKit IOReturn codes”, IOUSBHostDefinitions.h)
// trafiają do `USBLinkError` bez zmian; błąd spoza tej domeny (np. `nil` z inicjatora bez `NSError`) = jego `code`
// przy domenie Mach/OSStatus, inaczej `kIOReturnError`.
// Celowo brak resetu, `clearStall`, `abort` i control OUT (D3 §8.1: bez resetów w ciemno) oraz opcji
// `deviceCapture` (entitlement `com.apple.vm.device-access`, D3 §8.4).
// Otwarcie: najpierw bez opcji; przy `kIOReturnExclusiveAccess` jedna próba z `deviceSeize` (odpowiednik
// `USBDeviceOpenSeize`, którego libusb używa na macOS — E04–E07 szły przez libusb; pewność moderate, z pamięci
// źródeł libusb, nie sprawdzone tutaj) — prośba do właściciela usługi o zamknięcie
// (`kUSBHostMessageDeviceIsRequestingClose`). Właściciela z `UsbExclusiveOwner` („pid N, Nazwa”) czyta
// `exclusiveOwner(registryID:)` dla wyłączności (K0-35: obcy właściciel → busy, bez seize) i Stanu (H-D3-10; który
// wariant otwarcia zadziałał, mówi HW-12).
// Uwaga (HIPOTEZA, moderate): `configure(withValue: 1, matchInterfaces: true)` przy już ustawionej konfiguracji 1
// kończy interfejsy i rejestruje je od nowa (nagłówek IOUSBHostDevice.h) — HID przycisku zniknie na chwilę
// i wróci (zapasowy sygnał obecności w `ModuleDevice` mrugnie); E05 wymaga `set_configuration(1)` w tej samej sesji.
import Foundation
import IOKit
import IOUSBHost
import MOCore

final class IOUSBHostLink: USBLink {
  /// `kIOMessageServiceIsTerminated` (IOKit/IOMessage.h: `iokit_common_msg(0x010)`; makro nie przechodzi do Swifta).
  static let messageServiceIsTerminated: UInt32 = 0xE000_0010
  /// `kUSBHostMessageDeviceIsRequestingClose` (IOKit/usb/IOUSBHostFamilyDefinitions.h).
  static let messageDeviceIsRequestingClose: UInt32 = 0xE000_5003

  /// Zakończenie usługi otwartego urządzenia (odłączenie, uśpienie); argument = `registryID`. Wołane z wewnętrznej
  /// kolejki powiadomień IOUSBHost — odbiorca przekazuje dalej (`DirectUSBDriver.deviceRemoved`). Ustawiać przed `open`.
  var onTerminated: ((UInt64) -> Void)?
  /// Linie dziennika (dowolny wątek): klasy i liczby.
  var onLog: ((String) -> Void)?
  /// Diagnostyka HW-12: otwarcie wymagało `deviceSeize` (zapis na kolejce sesji, odczyt z wątku głównego — blokada).
  var openedWithSeize: Bool { diag { $0.seize } }
  /// Diagnostyka HW-12: ile ms po `configure` pojawił się interfejs 0.
  var interfaceWaitMs: Int? { diag { $0.ifaceWaitMs } }
  private struct Diagnostics {
    var seize = false
    var ifaceWaitMs: Int?
  }
  private let diagLock = NSLock()
  private var diagnostics = Diagnostics()
  private func diag<T>(_ f: (inout Diagnostics) -> T) -> T {
    diagLock.lock()
    defer { diagLock.unlock() }
    return f(&diagnostics)
  }

  /// Ile czekać na `IOUSBHostInterface` po `configure` („interfaces are not guaranteed to be immediately available”).
  let interfaceWaitLimitMs: Int
  private var device: IOUSBHostDevice?
  private var deviceService: io_service_t = 0
  private var interface: IOUSBHostInterface?
  private var interfaceService: io_service_t = 0
  private var pipes: [UInt8: IOUSBHostPipe] = [:]

  init(interfaceWaitLimitMs: Int = 2000) {
    self.interfaceWaitLimitMs = interfaceWaitLimitMs
  }

  deinit { close() }

  // MARK: rejestr (bez otwierania)

  /// `IOUSBHostDevice` z `idVendor`/`idProduct` w rejestrze; bezstanowe, bezpieczne wątkowo.
  static func devices(vid: UInt16, pid: UInt16) -> [USBDeviceInfo] {
    let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
    match["idVendor"] = Int(vid)
    match["idProduct"] = Int(pid)
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, match as CFDictionary, &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var out: [USBDeviceInfo] = []
    var s = IOIteratorNext(it)
    while s != 0 {
      var id: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(s, &id)
      out.append(USBDeviceInfo(
        registryID: id, vid: vid, pid: pid, bcdDevice: UInt16(truncatingIfNeeded: number(s, "bcdDevice")),
        locationID: UInt32(truncatingIfNeeded: number(s, "locationID"))))
      IOObjectRelease(s)
      s = IOIteratorNext(it)
    }
    return out.sorted { $0.registryID < $1.registryID }
  }

  /// Właściciel na wyłączność z właściwości `UsbExclusiveOwner` urządzenia („pid 123, UsbDisplay” → pid 123,
  /// „UsbDisplay”); nil = brak właściciela albo urządzenia. Sam odczyt rejestru.
  static func exclusiveOwner(registryID: UInt64) -> (pid: Int32?, name: String)? {
    guard let match = IORegistryEntryIDMatching(registryID) else { return nil }
    let s = IOServiceGetMatchingService(kIOMainPortDefault, match)
    guard s != 0 else { return nil }
    defer { IOObjectRelease(s) }
    guard let v = IORegistryEntryCreateCFProperty(s, "UsbExclusiveOwner" as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? String, !v.isEmpty
    else { return nil }
    let parts = v.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
    let pid = parts.first.flatMap { $0.hasPrefix("pid ") ? Int32($0.dropFirst(4)) : nil }
    let name = parts.count == 2 ? parts[1] : v
    return (pid, String((name.isEmpty ? "nieznany" : name).prefix(40)))
  }

  private static func number(_ s: io_service_t, _ key: String) -> Int {
    (IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?
      .intValue ?? -1
  }

  /// Kod IOReturn błędu IOUSBHost (bez zmian dla `IOUSBHostErrorDomain`).
  static func code(_ error: Error) -> Int32 {
    let e = error as NSError
    return IOReturnBridge.code(domain: e.domain, code: e.code, hostDomain: IOUSBHostErrorDomain)
  }

  // MARK: USBLink

  func enumerate(vid: UInt16, pid: UInt16) -> [USBDeviceInfo] { Self.devices(vid: vid, pid: pid) }

  func open(_ info: USBDeviceInfo) throws {
    close()
    guard let match = IORegistryEntryIDMatching(info.registryID) else { throw USBLinkError(.open, IOReturnCode.error) }
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, match)
    guard svc != 0 else { throw USBLinkError(.open, IOReturnCode.noDevice) }
    let id = info.registryID
    let handler: IOUSBHostInterestHandler = { [weak self] _, type, _ in
      if type == IOUSBHostLink.messageServiceIsTerminated {
        self?.onTerminated?(id)
      } else if type == IOUSBHostLink.messageDeviceIsRequestingClose {
        self?.onLog?("usb.link prośba innego klienta o zwolnienie urządzenia — trzymam do close()")
      }
    }
    do {
      device = try IOUSBHostDevice(__ioService: svc, options: [], queue: nil, interestHandler: handler)
      diag { $0.seize = false }
    } catch let first where Self.code(first) == IOReturnCode.exclusiveAccess {
      do {
        device = try IOUSBHostDevice(__ioService: svc, options: [.deviceSeize], queue: nil, interestHandler: handler)
        diag { $0.seize = true }
        onLog?("usb.link urządzenie otwarte z deviceSeize (zwykłe otwarcie: kIOReturnExclusiveAccess)")
      } catch {
        IOObjectRelease(svc)
        throw USBLinkError(.open, Self.code(error))
      }
    } catch {
      IOObjectRelease(svc)
      throw USBLinkError(.open, Self.code(error))
    }
    deviceService = svc  // obiekt IOUSBHost trzyma własną referencję; naszą zwalnia `close()`
  }

  func setConfiguration(_ value: UInt8) throws {
    guard let device else { throw USBLinkError(.setConfiguration, IOReturnCode.notOpen) }
    releaseInterface()  // konfiguracja kończy interfejsy — stary uchwyt interfejsu byłby martwy
    do {
      try device.__configure(withValue: Int(value), matchInterfaces: true)
    } catch {
      throw USBLinkError(.setConfiguration, Self.code(error))
    }
  }

  /// Interfejs `number` po `configure`: czekanie do `interfaceWaitLimitMs` na nowy wpis w rejestrze i jego otwarcie.
  /// Zajęty przez inny proces (`kIOReturnExclusiveAccess`) albo brak uprawnień → od razu (busy / accessDenied);
  /// inny błąd otwarcia tuż po `configure` = stary interfejs w trakcie kończenia → ponowienie po 10 ms.
  func claim(interface number: UInt8) throws {
    guard device != nil else { throw USBLinkError(.claim, IOReturnCode.notOpen) }
    releaseInterface()
    let start = DispatchTime.now().uptimeNanoseconds
    func elapsedMs() -> Int { Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }
    var last = IOReturnCode.timeout
    while true {
      let svc = Self.childInterface(of: deviceService, number: number)
      if svc != 0 {
        do {
          interface = try IOUSBHostInterface(__ioService: svc, options: [], queue: nil, interestHandler: nil)
          interfaceService = svc
          let waited = elapsedMs()
          diag { $0.ifaceWaitMs = waited }
          return
        } catch {
          IOObjectRelease(svc)
          let c = Self.code(error)
          if c == IOReturnCode.exclusiveAccess || c == IOReturnCode.notPrivileged || c == IOReturnCode.notPermitted {
            throw USBLinkError(.claim, c)  // zajęty → busy (D3 §8.4 pkt 2); bez uprawnień → fault(.accessDenied)
          }
          last = c
        }
      }
      guard elapsedMs() < interfaceWaitLimitMs else { throw USBLinkError(.claim, last) }
      usleep(10_000)  // kolejka sesji, nie wątek główny
    }
  }

  func controlIn(requestType: UInt8, request: UInt8, value: UInt16, index: UInt16, length: Int, timeoutMs: Int) throws
    -> Data
  {
    guard let device else { throw USBLinkError(.controlIn, IOReturnCode.notOpen) }
    guard requestType & 0x80 != 0, (0...0xFFFF).contains(length) else { throw USBLinkError(.controlIn, IOReturnCode.error) }
    let req = IOUSBDeviceRequest(
      bmRequestType: requestType, bRequest: request, wValue: value, wIndex: index, wLength: UInt16(length))
    guard let buf = NSMutableData(length: length) else { throw USBLinkError(.controlIn, IOReturnCode.error) }
    var n = 0
    do {
      try device.__send(req, data: buf, bytesTransferred: &n, completionTimeout: Self.seconds(timeoutMs))
    } catch {
      throw USBLinkError(.controlIn, Self.code(error))
    }
    return Data(bytes: buf.bytes, count: min(max(n, 0), length))
  }

  func bulkWrite(endpoint: UInt8, _ data: Data, timeoutMs: Int) throws -> Int {
    let p = try pipe(endpoint, .bulkWrite)
    guard endpoint & 0x80 == 0 else { throw USBLinkError(.bulkWrite, IOReturnCode.error) }
    let buf = NSMutableData(data: data)
    var n = 0
    do {
      try p.__sendIORequest(with: buf, bytesTransferred: &n, completionTimeout: Self.seconds(timeoutMs))
    } catch {
      throw USBLinkError(.bulkWrite, Self.code(error))
    }
    return min(max(n, 0), data.count)
  }

  func bulkRead(endpoint: UInt8, length: Int, timeoutMs: Int) throws -> Data {
    let p = try pipe(endpoint, .bulkRead)
    guard endpoint & 0x80 != 0, length > 0, let buf = NSMutableData(length: length) else {
      throw USBLinkError(.bulkRead, IOReturnCode.error)
    }
    var n = 0
    do {
      try p.__sendIORequest(with: buf, bytesTransferred: &n, completionTimeout: Self.seconds(timeoutMs))
    } catch {
      throw USBLinkError(.bulkRead, Self.code(error))
    }
    return Data(bytes: buf.bytes, count: min(max(n, 0), length))
  }

  /// Zwalnia rury, interfejs i urządzenie (`destroy` jest idempotentne; nasze referencje usług zwalniane po nim).
  func close() {
    releaseInterface()
    device?.destroy()
    device = nil
    if deviceService != 0 {
      IOObjectRelease(deviceService)
      deviceService = 0
    }
  }

  // MARK: pomocnicze

  private func releaseInterface() {
    pipes = [:]
    interface?.destroy()
    interface = nil
    if interfaceService != 0 {
      IOObjectRelease(interfaceService)
      interfaceService = 0
    }
  }

  private func pipe(_ endpoint: UInt8, _ op: USBLinkOp) throws -> IOUSBHostPipe {
    if let p = pipes[endpoint] { return p }
    guard let interface else { throw USBLinkError(op, IOReturnCode.notOpen) }
    do {
      let p = try interface.copyPipe(withAddress: Int(endpoint))
      pipes[endpoint] = p
      return p
    } catch {
      throw USBLinkError(op, Self.code(error))
    }
  }

  /// Limit IOUSBHost w sekundach; 0 znaczy „bez końca”, więc zawsze ≥ 1 ms.
  private static func seconds(_ ms: Int) -> TimeInterval { Double(max(1, ms)) / 1000 }

  /// Dziecko `IOUSBHostInterface` urządzenia z `bInterfaceNumber == number` (referencja do zwolnienia) albo 0.
  private static func childInterface(of device: io_service_t, number: UInt8) -> io_service_t {
    var it: io_iterator_t = 0
    guard device != 0, IORegistryEntryGetChildIterator(device, kIOServicePlane, &it) == KERN_SUCCESS else { return 0 }
    defer { IOObjectRelease(it) }
    var found: io_service_t = 0
    var s = IOIteratorNext(it)
    while s != 0 {
      if found == 0, IOObjectConformsTo(s, "IOUSBHostInterface") != 0, Self.number(s, "bInterfaceNumber") == Int(number) {
        found = s
      } else {
        IOObjectRelease(s)
      }
      s = IOIteratorNext(it)
    }
    return found
  }
}
