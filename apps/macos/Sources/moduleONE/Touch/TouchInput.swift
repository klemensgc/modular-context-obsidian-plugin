// Dotyk modułu (WP2-04, przeniesione z main.swift; plik `Touch/TouchInput.swift` wg D3 v2 §16.2, klasa zostaje `Touch`,
// bo zaczepy Pulpitu wołają `Touch.handle`/`Touch.now` i rozszerzają `Touch` — Pulpit/* do WP2-21b bez zmian).
// HID panelu dotykowego 0x27C0:0x0859 na wyłączność, stuknięcie / przewijanie z wyhamowaniem do strony przez most
// `__dok`, trasa kalibracji (w locie: `Touch.calibration` ustawia ModuleBoardController, K0-30). Sonda stuknięcia bez `textContent` (K0-32): strona oddaje tylko x, y, znacznik i klasy
// elementu, linię składa `SafeLog.tap` (MOCore/Diagnostics/Redaction.swift).
import Cocoa
import IOKit.hid
import MOCore

/// Raport „myszy bezwzględnej” panelu (0x07, 7 B): [0x07, przyciski (bit0 = palec), X u16 0…0x3FFF, Y u16 0…0x257F, kółko].
final class Touch {
  /// Tablica, do której idzie dotyk (BoardHost; wstrzykuje i podmienia ModuleBoardController).
  static var board: BoardHost!
  static let X_MAX = 16383.0, Y_MAX = 9599.0
  static let TAP_SLOP = 10.0 / 720.0     // ułamek szerokości: dalej = przewijanie
  static let FRICTION = 0.94
  static var down = false, scrolling = false
  static var start = CGPoint.zero, last = CGPoint.zero
  static var accDX = 0.0, accDY = 0.0
  static var gestureDY = 0, gestureOpen = false     // suma wysłanego dy (px CSS) w bieżącym geście — do logu
  static var lastAt = -1e12                         // ostatni raport dotyku (ms) — klawiatura Maca idzie na moduł tylko tuż po nim
  static var samples: [(t: Double, p: CGPoint)] = []
  static var flushTimer: Timer?, fling: Timer?
  static var buffers: [UnsafeMutablePointer<UInt8>] = []
  static var cal = Calibration.load(from: AppConfig.calibrationFile)
  // Tryb kalibracji: trasa dotyku i wyliczenie z 4 rogów w MOCore/Touch/Calibration.swift; tu log, strona i zapis.
  /// Zbieracz 4 rogów, gdy trwa kalibracja (ustawia i zdejmuje ModuleBoardController); nil = dotyk do tablicy.
  static var calibration: CalibrationCollector?
  /// Po zapisie kalibracji (ModuleBoardController wraca do tablicy po napisie „Gotowe”).
  static var onCalibrated: (() -> Void)?
  static func calibrationReport(isDown: Bool, rx: Double, ry: Double) {
    guard let step = calibration?.report(isDown: isDown, rx: rx, ry: ry) else { return }
    switch step {
    case .none:
      return
    case let .point(n, px, py):
      log("kalibracja: punkt \(n) surowo x=\(Int(px)) y=\(Int(py))")
      board.js("__cal.show(\(n))")
    case let .rejected(px, py):
      log("kalibracja: punkt \(Calibration.targets.count) surowo x=\(Int(px)) y=\(Int(py)) — punkty bez rozpiętości, zaczynam od nowa")
      board.js("__cal.show(0)")
    case let .done(px, py, c):
      log("kalibracja: punkt \(Calibration.targets.count) surowo x=\(Int(px)) y=\(Int(py))")
      cal = c
      if !c.save(to: AppConfig.calibrationFile) { log("kalibracja: nie zapisałem pliku \(AppConfig.calibrationFile) — działa do końca tego uruchomienia") }
      log("kalibracja zapisana: \(AppConfig.calibrationFile) x0=\(Int(c.x0)) x1=\(Int(c.x1)) y0=\(Int(c.y0)) y1=\(Int(c.y1)) swap=\(c.swap)")
      board.js("__cal.done()")
      onCalibrated?()
    }
  }

  static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
  static func px(_ d: Double) -> Double { d * Double(AppConfig.designWidth) }    // ułamek → px CSS

  /// zPowtorki: dotyk oddany tablicy przez uchwyt w rogu (Pulpit.swift) — nie wraca już do uchwytu.
  static func handle(isDown: Bool, x: Double, y: Double, zPowtorki: Bool = false) {
    let p = CGPoint(x: x, y: y), t = now()
    lastAt = t
    if !zPowtorki, Pulpit.przechwyc(isDown: isDown, x: x, y: y) { return }     // uchwyt w rogu i tryb pulpitu (Pulpit.swift)
    if isDown && !down {
      if fling != nil { fling?.invalidate(); fling = nil; endGesture() }    // nowy dotyk przerywa wyhamowanie
      ScrollAudit.gen += 1                                                        // sprawdzenie po poprzednim geście już nie rusza
      down = true; scrolling = false; start = p; last = p; accDX = 0; accDY = 0; samples = [(t, p)]
      gestureDY = 0; gestureOpen = false
      board.js("__dok.down(\(x),\(y))")
      return
    }
    if isDown && down {
      samples.append((t, p)); while samples.count > 2 && t - samples[0].t > 100 { samples.removeFirst() }
      if !scrolling && hypot(p.x - start.x, p.y - start.y) > TAP_SLOP { scrolling = true; gestureOpen = true; board.js("__dok.cancel(\(x),\(y))") }
      if scrolling {
        accDX += px(Double(last.x - p.x)); accDY += px(Double(last.y - p.y))
        if flushTimer == nil { flushTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: false) { _ in flush() } }
      }
      last = p
      return
    }
    if !isDown && down {
      down = false
      flushTimer?.invalidate(); flushTimer = nil; flush()
      if !scrolling {
        board.js("__dok.tap(\(start.x),\(start.y))")
        // Sonda: co jest pod palcem — tylko znacznik i klasy (do 40 znaków), nigdy tekst elementu (K0-32).
        let probe = "(function(){var x=Math.round(\(start.x)*innerWidth),y=Math.round(\(start.y)*innerHeight),e=document.elementFromPoint(x,y);return JSON.stringify({x:x,y:y,tag:e?e.tagName:null,cls:e?String(e.className).slice(0,40):null});})()"
        let (tx, ty) = (Double(start.x), Double(start.y))
        board.web.evaluateJavaScript(probe) { r, _ in log(SafeLog.tap(x: tx, y: ty, probe: r as? String)) }
        ScrollAudit.afterGesture()       // stuknięcie też (focus albo przerysowanie mogło przewinąć coś, czego palcem nie cofniesz)
        return
      }
      guard let a = samples.first, let b = samples.last else { endGesture(); return }
      let dt = max(1, b.t - a.t)
      var vx = px(Double(a.p.x - b.p.x)) / dt * 16, vy = px(Double(a.p.y - b.p.y)) / dt * 16
      if hypot(vx, vy) < 2 { endGesture(); return }
      let at = last
      var rx = 0.0, ry = 0.0      // ułamki piksela niesione między klatkami wyhamowania
      fling = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { tm in
        if hypot(vx, vy) <= 0.5 { tm.invalidate(); fling = nil; endGesture(); return }
        rx += vx; ry += vy
        let sx = Int(rx.rounded()), sy = Int(ry.rounded())
        rx -= Double(sx); ry -= Double(sy)
        vx *= FRICTION; vy *= FRICTION
        if sx == 0 && sy == 0 { return }      // klatka poniżej piksela: tylko wytłumienie
        gestureDY += sy
        board.js("__dok.scroll(\(at.x),\(at.y),\(sx),\(sy))")
      }
    }
  }
  /// Do strony idą całe piksele; ułamek zostaje w akumulatorze na następną porcję, a porcja 0,0 nie wychodzi
  /// (w stronie uruchamiała zapas i nadpisywała wynik gestu w logu).
  static func flush() {
    flushTimer = nil
    let sx = Int(accDX.rounded()), sy = Int(accDY.rounded())
    accDX -= Double(sx); accDY -= Double(sy)
    if sx == 0 && sy == 0 { return }
    gestureDY += sy
    board.js("__dok.scroll(\(last.x),\(last.y),\(sx),\(sy))")
  }
  /// Koniec gestu przewijania (palec w górę bez wyhamowania albo wyhamowanie stanęło): jedna linia w logu —
  /// co strona przewinęła i gdzie stanęła. Dowód z urządzenia, gdy „nie da się przewinąć do końca”.
  static func endGesture() {
    guard gestureOpen else { return }
    gestureOpen = false
    let sum = gestureDY
    board.web.evaluateJavaScript("__dok.end()") { r, _ in
      var what = "nic (brak elementu pod palcem)"
      if let s = r as? String, let d = s.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
        what = "\(o["el"] ?? "?") \(o["top"] ?? "?")/\(o["max"] ?? "?")"
        if (o["fallback"] as? Bool) == true { what += " (zapas: brak przewijalnego przodka)" }
        if (o["cancelled"] as? Bool) == true { what += " (strona anulowała kółko)" }
      }
      log("przewinięcie Σdy=\(sum) → \(what)")
      ScrollAudit.afterGesture()
    }
  }

  static func start(manager: IOHIDManager) {
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x27C0, kIOHIDProductIDKey: 0x0859] as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
      let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
      Touch.buffers.append(buf)
      IOHIDDeviceRegisterInputReportCallback(device, buf, 64, { _, result, _, _, _, report, length in
        guard result == kIOReturnSuccess else { return }
        guard length == 7, report[0] == 0x07 else { ModuleDevice.raw("dotyk", report, length); return }
        let isDown = report[1] & 0x01 == 1
        let rx = Double(Int(report[2]) | Int(report[3]) << 8), ry = Double(Int(report[4]) | Int(report[5]) << 8)
        DispatchQueue.main.async {
          guard Touch.board != nil else { return }      // dotyk bywa przed ekranem (sterownik dopiero startuje): tablicy jeszcze nie ma
          if Touch.calibration != nil { Touch.calibrationReport(isDown: isDown, rx: rx, ry: ry); return }
          let (x, y) = Touch.cal.map(rx: rx, ry: ry)
          Touch.handle(isDown: isDown, x: x, y: y)
        }
      }, nil)
    }, nil)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    openManager(manager)
  }
  /// Bez zgody „Monitorowanie wejścia” otwarcie się nie uda: prośba o zgodę raz, potem ponowna próba co 10 s (bez restartu).
  static var openTries = 0
  static func openManager(_ manager: IOHIDManager) {
    let rc = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    if rc == kIOReturnSuccess { log("dotyk: urządzenie przejęte na wyłączność (gdy jest podłączone)"); return }
    if openTries == 0 {
      log(String(format: "dotyk: błąd otwarcia 0x%08x — potrzebna zgoda Ustawienia › Prywatność › Monitorowanie wejścia dla Ekranika; ponawiam co 10 s", UInt32(bitPattern: rc)))
      if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
    }
    openTries += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { openManager(manager) }
  }
}
