// Obce okna na module (WP2-04, przeniesione z main.swift): przegląd co sekundę i przy zmianie aktywnej aplikacji,
// przestawienie przez Dostępność (AX) na ekran główny. Geometria (cgRect, onModule, evictTarget):
// Sources/MOCore/Evict/EvictGeometry.swift. Wyłącznik `settings.evictWindows` (MOCore/Config/Flags.swift, domyślnie
// włączony, K0-30). Dziennik bez tytułów cudzych okien (K0-32, K0-32a): tytuł z kCGWindowName albo AX jest od razu
// zamieniany na długość i skrót (`titleLen`, `titleTag`, MOCore/Diagnostics/Redaction.swift) — w zmiennych go nie ma.
import Cocoa
import ApplicationServices
import MOCore

/// macOS potrafi otworzyć okno innej aplikacji na ekranie modułu (np. Ustawienia systemowe otwarte
/// na ekranie modułu), pod tablicą na poziomie wygaszacza — niewidoczne i nieosiągalne. Co sekundę i przy każdej
/// zmianie aktywnej aplikacji takie okna przestawiamy przez Dostępność (AX) na ekran główny.
enum Evict {
  static var timer: Timer?
  static var trusted = false
  static var backoff: [Int: Double] = [:]       // numer okna → do kiedy nie próbujemy (nieudane / aplikacja oddaje je na moduł)
  static var movedAt: [Int: Double] = [:]       // numer okna → kiedy je przestawiliśmy
  static var noted = Set<Int>()                 // okna już opisane w logu jako nieprzestawialne (bez spamu co sekundę)
  static var unfull = Set<Int>()                // okna, którym już raz zdjęliśmy pełny ekran
  static var busy = false                       // przestawianie trwa w tle — kolejny przegląd czeka
  /// Wywołania AX idą w tle: wolna albo zawieszona aplikacja (do 0,5 s na wywołanie, kilka wywołań na okno) nie
  /// zatrzyma wątku głównego, a z nim dotyku. Stan powyżej zmienia tylko wątek główny (wyniki wracają przez Outcome).
  static let queue = DispatchQueue(label: "ekranik.evict", qos: .utility)
  /// Okno na module: numer, ramka (CG), aplikacja i — zamiast tytułu (K0-32a) — jego długość i skrót.
  typealias Win = (num: Int, rect: CGRect, app: String, titleLen: Int, titleTag: String)
  enum Outcome {
    case moved([Int], [String])                               // okna do movedAt (puste, gdy coś się nie udało), linie do logu
    case gaveUp([Int], String, Int, String, String, Double)   // okna, aplikacja, długość i skrót tytułu, powód, za ile s ponowić
    case leftFullScreen([Int], String)                        // okna, którym zdjęliśmy pełny ekran, linia do logu
  }
  // Systemowe procesy rysujące na każdym ekranie (i sterownik modułu); i tak nie mają warstwy 0, to druga linia
  // obrony. Po identyfikatorze, bo nazwy właścicieli okien są zlokalizowane („Centrum sterowania”).
  static let skipBundles: Set<String> = ["com.apple.dock", "com.apple.controlcenter", "com.apple.notificationcenterui",
    "com.apple.systemuiserver", "com.apple.Spotlight", "com.apple.WindowManager", "com.apple.screencaptureui",
    "com.apple.loginwindow", "com.artinchip.usbdisplay"]

  static func start() {
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)    // zawieszona aplikacja nie blokuje przestawiania na 6 s
    trusted = AXIsProcessTrusted()
    if !trusted { warnUntrusted() }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in sweep() }
    timer?.tolerance = 0.3
    DispatchQueue.main.async { sweep() }       // okno, które już stoi na module przy starcie
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
      sweep()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sweep() }     // okno aktywowanej aplikacji pojawia się chwilę później
    }
  }
  static func warnUntrusted() {
    log("brak zgody Dostępność — okien, które macOS postawi na module, nie przeniosę na główny ekran. Włącz: Ustawienia systemowe → Prywatność i ochrona → Dostępność → Ekranik (zgoda działa od razu, bez restartu)")
  }

  static func sweep() {
    guard Flags.standard.evictWindows else { return }      // wyłącznik w Ustawieniach (K0-30), domyślnie włączony
    if Tryb.teraz == .pulpit { return }      // w trybie pulpitu okna na module są chciane (Pulpit.swift)
    if busy { return }      // poprzednie przestawianie jeszcze trwa (np. wolna aplikacja)
    guard let mod = moduleScreen(), let primary = NSScreen.screens.first else { return }
    if NSEvent.pressedMouseButtons != 0 { return }      // właściciel coś właśnie przeciąga — nie wyrywamy okna spod kursora
    let h = primary.frame.height
    let modCG = cgRect(mod.frame, primaryHeight: h), vis = cgRect(primary.visibleFrame, primaryHeight: h)
    guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
    let me = getpid(), t = ProcessInfo.processInfo.systemUptime
    var found: [pid_t: [Win]] = [:]
    for w in info {
      guard (w[kCGWindowLayer as String] as? Int) == 0,
            let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
            let num = w[kCGWindowNumber as String] as? Int,
            let bd = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bd as CFDictionary),
            r.width >= 40, r.height >= 40, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01, onModule(r, modCG) else { continue }
      if let until = backoff[num], until > t { continue }
      // Tylko okna zwykłych aplikacji (Window Server i procesy w tle nie są NSRunningApplication z polityką ≠ prohibited).
      guard let ra = NSRunningApplication(processIdentifier: pid), ra.activationPolicy != .prohibited,
            !skipBundles.contains(ra.bundleIdentifier ?? "") else { continue }
      let owner = w[kCGWindowOwnerName as String] as? String ?? ra.localizedName ?? "?"
      let tytul = cgTitle(w)
      // Przestawione przed chwilą, a znów na module: aplikacja je oddaje (np. pełny ekran) — nie siłujemy się.
      if let m = movedAt[num], t - m < 10 { giveUp([num], owner, tytul.len, tytul.tag, "aplikacja oddaje je na moduł", t); continue }
      found[pid, default: []].append((num, r, owner, tytul.len, tytul.tag))
    }
    if movedAt.count > 100 { movedAt = movedAt.filter { t - $0.value < 60 } }
    if backoff.count > 100 { backoff = backoff.filter { $0.value > t } }
    if unfull.count > 200 { unfull.removeAll() }
    if found.isEmpty { return }
    let ok = AXIsProcessTrusted()
    if ok != trusted { trusted = ok; if ok { log("zgoda Dostępność jest — przenoszę okna z modułu") } else { warnUntrusted() } }
    if !ok {
      for w in found.values.joined() where noted.insert(w.num).inserted { log("okno \(SafeLog.window(app: w.app, titleLen: w.titleLen, titleTag: w.titleTag)) stoi na module — bez zgody Dostępność go nie przeniosę") }
      return
    }
    let jobs = Array(found), skipFull = unfull
    busy = true
    queue.async {
      var out: [Outcome] = []
      for (pid, wins) in jobs { out += move(pid: pid, wins: wins, module: modCG, onto: vis, unfull: skipFull) }
      DispatchQueue.main.async {
        let t = ProcessInfo.processInfo.systemUptime
        for o in out {
          switch o {
          case let .moved(nums, lines): lines.forEach { log($0) }; for n in nums { movedAt[n] = t }
          case let .gaveUp(nums, app, len, tag, why, wait): giveUp(nums, app, len, tag, why, t, wait: wait)
          case let .leftFullScreen(nums, line): log(line); for n in nums { unfull.insert(n); backoff[n] = t + 3 }   // przestawi je przegląd po animacji
          }
        }
        busy = false
      }
    }
  }

  static func axFrame(_ e: AXUIElement) -> CGRect? {
    var pv: CFTypeRef?, sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &pv) == .success,
          AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &sv) == .success,
          let pv, let sv, CFGetTypeID(pv) == AXValueGetTypeID(), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero, s = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &p)
    AXValueGetValue(sv as! AXValue, .cgSize, &s)
    return CGRect(origin: p, size: s)
  }
  /// Tytuł okna z AX od razu jako długość i skrót (K0-32a): sam tytuł nie wychodzi z tej funkcji.
  static func axTitle(_ e: AXUIElement) -> (len: Int, tag: String) {
    var v: CFTypeRef?
    AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &v)
    let t = v as? String ?? ""
    return (SafeLog.titleLen(t), SafeLog.titleTag(t))
  }
  /// Tytuł okna z listy okien (kCGWindowName) od razu jako długość i skrót — jak axTitle.
  static func cgTitle(_ w: [String: Any]) -> (len: Int, tag: String) {
    let t = w[kCGWindowName as String] as? String ?? ""
    return (SafeLog.titleLen(t), SafeLog.titleTag(t))
  }
  static func axFullScreen(_ e: AXUIElement) -> Bool {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, "AXFullScreen" as CFString, &v) == .success && (v as? Bool) == true
  }

  /// W tle (queue): tylko AX i obliczenia, bez stanu Evict i bez logu — wszystko wraca jako Outcome.
  static func move(pid: pid_t, wins: [Win], module: CGRect, onto vis: CGRect, unfull: Set<Int>) -> [Outcome] {
    if Tryb.pulpitWTle { return [] }      // pulpit włączył się po przeglądzie: okna na module są już chciane
    let app = wins[0].app, nums = wins.map { $0.num }
    var v: CFTypeRef?
    let axApp = AXUIElementCreateApplication(pid)
    let all = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v) == .success ? (v as? [AXUIElement] ?? []) : []
    let frames = all.compactMap { e in axFrame(e).map { (e, $0) } }
    func near(_ a: CGRect, _ b: CGRect) -> Bool {
      abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
    // Okno AX po ramce z listy okien; gdy nic się nie zgadza (np. okno się właśnie animuje) — wszystkie okna
    // tej aplikacji, które stoją na module.
    var targets: [(el: AXUIElement, frame: CGRect, titleLen: Int, titleTag: String, nums: [Int])] = []
    for w in wins { if let m = frames.first(where: { near($0.1, w.rect) }) { targets.append((m.0, m.1, w.titleLen, w.titleTag, [w.num])) } }
    if targets.isEmpty { targets = frames.filter { onModule($0.1, module) }.map { ($0.0, $0.1, 0, "", nums) } }
    if targets.isEmpty { return [.gaveUp(nums, app, wins[0].titleLen, wins[0].titleTag, "Dostępność nie widzi tego okna", 30)] }
    var out: [Outcome] = [], lines: [String] = [], failed = false
    for tg in targets {
      if Tryb.pulpitWTle { failed = true; break }      // jak wyżej, między oknami tej aplikacji
      let tytul = tg.titleLen == 0 ? axTitle(tg.el) : (len: tg.titleLen, tag: tg.titleTag)
      let okno = SafeLog.window(app: app, titleLen: tytul.len, titleTag: tytul.tag)
      // Pełny ekran (gdy każdy ekran ma własne biurka, moduł też): AX takiego okna nie przestawi.
      // Raz zdejmujemy pełny ekran, a okno przestawia kolejny przegląd po animacji; gdy znów jest w pełnym
      // ekranie (albo zdjąć się nie dało), odpuszczamy na 10 minut zamiast próbować co 30 s.
      if axFullScreen(tg.el) {
        failed = true
        if !tg.nums.contains(where: { unfull.contains($0) }),
           AXUIElementSetAttributeValue(tg.el, "AXFullScreen" as CFString, kCFBooleanFalse) == .success {
          out.append(.leftFullScreen(tg.nums, "okno \(okno) było w pełnym ekranie na module — zdejmuję pełny ekran, potem przeniosę je na główny ekran"))
        } else {
          out.append(.gaveUp(tg.nums, app, tytul.len, tytul.tag, "pełny ekran na module", 600))
        }
        continue
      }
      var p = evictTarget(for: tg.frame, onto: vis, module: module)
      guard let val = AXValueCreate(.cgPoint, &p) else { continue }
      let rc = AXUIElementSetAttributeValue(tg.el, kAXPositionAttribute as CFString, val)
      if rc == .success, let a = axFrame(tg.el), !onModule(a, module) {
        lines.append("przeniesiono okno \(okno) z modułu na główny ekran (\(Int(tg.frame.minX)),\(Int(tg.frame.minY)) → \(Int(a.minX)),\(Int(a.minY)))")
      } else {
        failed = true
        out.append(.gaveUp(nums, app, tytul.len, tytul.tag, "AX \(rc.rawValue)", 30))
      }
    }
    return [.moved(failed ? [] : nums, lines)] + out
  }
  /// Nie próbujemy przez `wait` sekund; opis w logu tylko raz na okno.
  static func giveUp(_ nums: [Int], _ app: String, _ titleLen: Int, _ titleTag: String, _ why: String, _ t: Double, wait: Double = 30) {
    for n in nums { backoff[n] = t + wait; movedAt[n] = nil }
    let again = wait >= 120 ? "\(Int(wait / 60)) min" : "\(Int(wait)) s"
    if nums.contains(where: { noted.insert($0).inserted }) { log("nie przeniosłem okna \(SafeLog.window(app: app, titleLen: titleLen, titleTag: titleTag)) z modułu (\(why)) — ponowię za \(again)") }
  }
}
