// Urządzenie USB modułu 0x33C3:0x0E05 (układ wyświetlacza ArtInChip; WP2-04 → WP2-11, D3 v2 §8.3, §10, §16.2).
// WP2-04 przeniósł z main.swift dawne `enum Button` (nasłuch HID przycisku bez przejęcia, raporty do logu
// szesnastkowo, do rozpoznania przycisku) i `ensureUsbDisplay()`. WP2-11 dokłada OBECNOŚĆ urządzenia (K0-30: reguła
// „kształtu” ekranu tylko przy obecnym USB; D3 §8.3: wejście backendu Compat):
//   · główny sygnał: `IOServiceAddMatchingNotification` (`kIOFirstMatchNotification`/`kIOTerminatedNotification`)
//     na `IOUSBHostDevice` z `idVendor = 0x33C3`, `idProduct = 0x0E05` — tylko odczyt rejestru, urządzenia się nie
//     otwiera (żadnej transakcji USB); opis: `registryID`, `bcdDevice`, `locationID` (`DisplayDeviceInfo`);
//   · sygnał zapasowy: ten sam nasłuch HID przycisku (dopasowanie i usunięcie urządzenia HID modułu, bez przejęcia);
//   · gdy powiadomień rejestru nie udało się uzbroić — obecność „nieznana” (`ModuleScreen` liczy ją jak obecną,
//     czyli wybór ekranu jak przed WP2), a `devices` daje urządzenie zastępcze, żeby Compat działał jak dawniej.
// Każda zmiana listy urządzeń: unieważnienie pamięci `ModuleScreen`, jedna linia `usb.module …` w logu,
// obserwatorzy z `observePresence` (koordynator). `ensureUsbDisplay()` woła backend Compat raz na otwarcie urządzenia
// (`UsbDisplayCompat.open`) i instalacja sterownika — już nie dopasowanie HID, bo przy DirectUSB (WP2-19) UsbDisplay
// ma nie ruszać. Tylko wątek główny (powiadomienia IOKit i HID na głównej pętli).
import Cocoa
import IOKit
import IOKit.hid
import MOCore

/// Każdy raport z modułu, który nie jest dotykiem, trafia do logu (szesnastkowo), żeby ustalić, co wysyła przycisk.
/// Układ wyświetlacza ArtInChip słuchamy bez przejmowania, bo jego HID obsługuje też sterownik UsbDisplay.
enum ModuleDevice {
  static var lastHex = "", lastAt = 0.0, lines = 0
  static var buffers: [UnsafeMutablePointer<UInt8>] = []
  static func raw(_ src: String, _ report: UnsafeMutablePointer<UInt8>, _ length: CFIndex) {
    let hex = (0..<min(Int(length), 32)).map { String(format: "%02x", report[$0]) }.joined(separator: " ")
    DispatchQueue.main.async {
      let t = Date().timeIntervalSince1970
      if hex == lastHex && t - lastAt < 0.3 { return }
      lastHex = hex; lastAt = t
      lines += 1
      if lines <= 400 { log("raport \(src) len=\(length): \(hex)") }
    }
  }
  /// Nasłuch HID przycisku (bez przejęcia) i obecność USB w IORegistry. Raz, z `AppDelegate` (krok 9).
  static func start() {
    startPresence()
    guard manager == nil else { return }
    let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatching(m, [kIOHIDVendorIDKey: 0x33C3, kIOHIDProductIDKey: 0x0E05] as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(m, { _, _, _, device in
      let loc = ModuleDevice.hidLocation(device)
      DispatchQueue.main.async { ModuleDevice.hidChanged(location: loc, added: true) }   // zapasowy sygnał obecności
      let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
      ModuleDevice.buffers.append(buf)
      IOHIDDeviceRegisterInputReportCallback(device, buf, 256, { _, result, _, _, _, report, length in
        if result == kIOReturnSuccess { ModuleDevice.raw("wyświetlacz", report, length) }
      }, nil)
    }, nil)
    IOHIDManagerRegisterDeviceRemovalCallback(m, { _, _, _, device in
      let loc = ModuleDevice.hidLocation(device)
      DispatchQueue.main.async { ModuleDevice.hidChanged(location: loc, added: false) }
    }, nil)
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    let rc = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
    log(rc == kIOReturnSuccess ? "przycisk: nasłuch wyświetlacza ArtInChip" : String(format: "przycisk: błąd otwarcia ArtInChip 0x%08x", UInt32(bitPattern: rc)))
    manager = m
  }
  static var manager: IOHIDManager?
}

// MARK: - obecność USB (WP2-11)

extension ModuleDevice {
  /// Czy urządzenie USB modułu jest w IORegistry (K0-30: reguła „kształtu” ekranu tylko przy obecnym USB).
  enum UsbPresence { case unknown, present, absent }

  /// `.unknown` przed `start()` i gdy powiadomień rejestru nie udało się uzbroić (bez urządzenia HID): wybór ekranu
  /// jak przed WP2 (ModuleScreen liczy `.unknown` jak obecne).
  static var usbPresence: UsbPresence {
    if !registry.isEmpty || !hid.isEmpty { return .present }
    return registryArmed ? .absent : .unknown
  }

  /// Urządzenia modułu do `DisplayTransport.enumerate()`: z rejestru; zapasowo z HID (`registryID == 0`); przy
  /// obecności nieznanej — urządzenie zastępcze (Compat ruszy jak przed WP2).
  static var devices: [DisplayDeviceInfo] {
    if !registry.isEmpty { return registry.values.sorted { $0.registryID < $1.registryID } }
    if !hid.isEmpty {
      return hid.keys.sorted().map { DisplayDeviceInfo(registryID: 0, bcdDevice: 0, locationID: $0) }
    }
    return registryArmed ? [] : [DisplayDeviceInfo(registryID: 0, bcdDevice: 0, locationID: 0)]
  }

  /// Obserwator zmian listy urządzeń (wątek główny). Zwraca klucz do `removePresenceObserver`.
  @discardableResult
  static func observePresence(_ f: @escaping () -> Void) -> UUID {
    let id = UUID()
    presenceListeners[id] = f
    return id
  }

  static func removePresenceObserver(_ id: UUID) { presenceListeners[id] = nil }

  // Stan (tylko wątek główny).
  private static var notifyPort: IONotificationPortRef?
  private static var addedIterator: io_iterator_t = 0
  private static var removedIterator: io_iterator_t = 0
  private static var registryArmed = false
  private static var registry: [UInt64: DisplayDeviceInfo] = [:]
  /// Urządzenia HID modułu po `locationID` (liczba dopasowań, bo moduł ma jeden interfejs HID, ale bez założeń).
  private static var hid: [UInt32: Int] = [:]
  private static var presenceListeners: [UUID: () -> Void] = [:]
  private static var lastDevices: [DisplayDeviceInfo] = []

  /// Powiadomienia rejestru o pojawieniu się i zniknięciu `IOUSBHostDevice` 0x33C3:0x0E05. Idempotentne.
  private static func startPresence() {
    guard notifyPort == nil else { return }
    guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
      log("usb.module: brak portu powiadomień IOKit — obecność nieznana (wybór ekranu jak przed WP2)")
      return
    }
    notifyPort = port
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
    // Słownik dopasowania jest „zjadany” przez IOServiceAddMatchingNotification — osobny na każde wywołanie.
    func matching() -> CFDictionary {
      let d = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
      d["idVendor"] = Int(DeviceProfile.moduleONE.vid)
      d["idProduct"] = Int(DeviceProfile.moduleONE.pid)
      return d as CFDictionary
    }
    let added = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching(), { _, it in
      ModuleDevice.drain(it, added: true)
    }, nil, &addedIterator)
    let removed = IOServiceAddMatchingNotification(port, kIOTerminatedNotification, matching(), { _, it in
      ModuleDevice.drain(it, added: false)
    }, nil, &removedIterator)
    guard added == KERN_SUCCESS, removed == KERN_SUCCESS else {
      log(String(format: "usb.module: powiadomienia rejestru nieuzbrojone (0x%08x/0x%08x) — obecność z HID albo nieznana",
                 UInt32(bitPattern: added), UInt32(bitPattern: removed)))
      if addedIterator != 0 { drainQuietly(addedIterator) }
      return
    }
    registryArmed = true
    // Opróżnienie iteratorów uzbraja powiadomienia i daje urządzenia podłączone przed startem.
    drain(addedIterator, added: true, notify: false)
    drain(removedIterator, added: false, notify: false)
    log("usb.module: obecność z IORegistry (\(registry.isEmpty ? "brak modułu" : "moduł podłączony"))")
    presenceChanged()
  }

  private static func drain(_ it: io_iterator_t, added: Bool, notify: Bool = true) {
    var s = IOIteratorNext(it)
    while s != 0 {
      var id: UInt64 = 0
      IORegistryEntryGetRegistryEntryID(s, &id)
      if added {
        registry[id] = DisplayDeviceInfo(
          registryID: id, bcdDevice: UInt16(truncatingIfNeeded: number(s, "bcdDevice")),
          locationID: UInt32(truncatingIfNeeded: number(s, "locationID")))
      } else {
        registry[id] = nil
      }
      IOObjectRelease(s)
      s = IOIteratorNext(it)
    }
    if notify { presenceChanged() }
  }

  private static func drainQuietly(_ it: io_iterator_t) {
    var s = IOIteratorNext(it)
    while s != 0 { IOObjectRelease(s); s = IOIteratorNext(it) }
  }

  private static func number(_ s: io_service_t, _ key: String) -> Int {
    (IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
  }

  fileprivate static func hidLocation(_ d: IOHIDDevice) -> UInt32 {
    UInt32(truncatingIfNeeded: (IOHIDDeviceGetProperty(d, kIOHIDLocationIDKey as CFString) as? NSNumber)?.intValue ?? 0)
  }

  fileprivate static func hidChanged(location: UInt32, added: Bool) {
    if added {
      hid[location, default: 0] += 1
    } else if let n = hid[location] {
      hid[location] = n > 1 ? n - 1 : nil
    }
    presenceChanged()
  }

  /// Zmiana listy urządzeń → pamięć ekranu modułu nieważna, linia w logu, obserwatorzy.
  private static func presenceChanged() {
    let now = devices
    guard now != lastDevices else { return }
    let was = lastDevices
    lastDevices = now
    ModuleScreen.invalidate()
    let source = !registry.isEmpty ? "rejestr" : (!hid.isEmpty ? "HID" : (registryArmed ? "-" : "nieznana"))
    if now.isEmpty {
      log("usb.module odłączony (było \(was.count))")
    } else {
      log("usb.module obecny (\(source)): " + now.map(\.description).joined(separator: ", "))
    }
    presenceListeners.values.forEach { $0() }
  }
}

// MARK: - sterownik

extension ModuleDevice {
  /// Moduł podłączony (układ ArtInChip na USB) → sterownik UsbDisplay musi działać, inaczej ekran modułu się nie pojawi.
  static func ensureUsbDisplay() {
    let id = "com.artinchip.usbdisplay"
    if !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty { return }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { log("brak UsbDisplay.app — ekranu modułu nie będzie"); return }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
      log(err == nil ? "uruchomiłem UsbDisplay (moduł podłączony)" : "UsbDisplay się nie uruchomił: \(err!.localizedDescription)")
    }
  }
}
