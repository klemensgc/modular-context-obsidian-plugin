// Zrzut ekranu w aplikacji (D1 v2 §4.1–4.5, D1-08, D1-09, D1-25, D1-35, D1-40, D1-42, D1-43, §7.7, §10, §11; D3 v2
// §3.5, §13.2, §13.5; K0-21, K0-21a, K0-21b, K0-30, K0-31b, K0-32; WP2-27 = WP5-12). `ScreenShot` = `BoardShooter`
// mostu z WP2-24: `BoardBridge` przyjmuje `{shot:"capture", rid}` tylko z gestem `0 ≤ ms < 2500` w tym samym widoku
// i po świeżej kontroli zaufanego demona (K0-31b), potem woła `capture(rid:for:)` na wątku głównym. Tutaj:
//   1. limit: jedno zrzucanie naraz i najwyżej jeden zrzut na 2 s na aplikację (`CaptureThrottle`) → `rate-limited`;
//      zrzucanie bez wyniku po `captureTimeout` → `capture-failed` (spóźniony wynik idzie do kosza);
//   2. zgoda Nagrywanie ekranu z `Permissions` (odczyt bez monitu): zgoda czeka na ponowne uruchomienie (D1-40,
//      `screenRelaunchNeeded`) → `relaunch-needed` + restart przez `App/Relaunch.swift`; brak zgody i jeszcze bez prośby
//      w tej instalacji → prośba systemu (jesteśmy w ścieżce gestu) + `screen-denied`; brak zgody po prośbie →
//      `screen-denied` (strona pokazuje przełącznik wygaszony i `{perm:"open", what:"screen"}`, D1 §6.1);
//   3. `SCShareableContent` → ekran z paskiem menu (`CGMainDisplayID`, K0-21: tak też mówi UI strony) → filtr bez
//      aplikacji moduleONE (okno tablicy, panel modułu, uchwyt Pulpitu, ikona paska stanu) i bez kursora → jeden
//      `SCScreenshotManager.captureImage` z długą krawędzią 1568 px (`CaptureLogic.fitLongEdge`);
//   4. PNG (ImageIO) ≤ 3,5 MiB (K0-21b): za duży → to samo ujęcie zmniejszone do 1280, potem 1024 px
//      (`CaptureLogic.afterEncoding`), dalej `too-big`; zmniejszenie ujęcia, nie nowy zrzut — do Claude idzie obraz
//      z chwili włączenia przełącznika (D1-09);
//   5. zapis atomowy: katalog `captures` z `AppConfig.paths` (0700, gdy go nie ma) → `.<name>.png.tmp` (0600,
//      `O_EXCL|O_NOFOLLOW`) → `renamex_np(RENAME_EXCL)` do `<name>.png`; nazwa wyłącznie z `CaptureLogic.newName`
//      (K0-21a: bez rozszerzenia, czas lokalny + 6 znaków `[a-z0-9]` z generatora systemowego), nigdy z wiadomości;
//   6. miniatura JPEG 0,7, długa krawędź 360 px jako `data:` (strona nie dostaje pliku, demon — nazwę, D1-10);
//   7. wątek główny: widok-autor nadal ten sam → `BoardBridge.registerShot(name, author:)` (ewidencja D1-42/43:
//      `discard`/`used`, sieroty po 60 s i kasowanie plików robi most) i `__moShot({rid, ok, name, w, h, bytes,
//      thumb})`; widok zniknął w trakcie → plik usunięty, bez odpowiedzi.
// Ponowne uruchomienie po zgodzie (D1-40): bez zadań w toku — od razu (`Relaunch.now`), z zadaniami albo
// oczekującymi decyzjami — okno „Zrzut zadziała po ponownym uruchomieniu moduleONE” z licznikiem
// (`L10n.busyDescription`) i przyciskiem „Uruchom ponownie”.
// Log tylko klasami i liczbami (`zrzut: …`): bez nazwy pliku, ścieżki, treści i tytułów okien (K0-32, D1 §4.5 —
// plik nie trafia do logów ani raportu). Moduł jako ekran główny w Compat (K0-21: zrzut pokaże tapetę) liczy
// `BoardWebConfig.mainIsModule()` dla `shotInfo`; tutaj tylko linia w logu.
//
// Wpięcie (kolejka `AppDelegate.swift`, pakiet po WP2-wpiecie): w `startModule()` po `ViewerLease.shared.start(port:)`
// i `BoardBridge.shared.start()` — `ScreenShot.install()`. Od tej chwili `__mo.shot = true` (`BoardCaps.shotAvailable`),
// a `shotInfo.permission` mówi, czy przełącznik jest aktywny. Bez wpięcia most odpowiada jak dotąd `capture-failed`.
//
// Teksty natywne (jedno okno D1-40): klucz `shot.relaunch.title` czeka na `Resources/pl.lproj/Localizable.strings`
// (pakiet z dostępem do pliku: WP2-wpiecie/WP2-16) — do tego czasu stała `ScreenShotText` poniżej; przyciski i licznik
// z istniejących kluczy `relaunch.busy.confirm`, `common.cancel`, `busy.*`.
import Cocoa
import ImageIO
import MOCore
import ScreenCaptureKit
import WebKit

/// Decyzja przed zrzutem (zgoda Nagrywanie ekranu, D1 §10–11, D1-40).
enum ScreenShotGate: Equatable {
  /// Zgoda jest — zrzut.
  case capture
  /// Zgoda nadana po starcie procesu (albo system odmówił mimo zgody) — `relaunch-needed` + ponowne uruchomienie.
  case relaunch
  /// Brak zgody, w tej instalacji jeszcze bez prośby — prośba systemu (ścieżka gestu) + `screen-denied`.
  case request
  /// Brak zgody po prośbie — `screen-denied` (Ustawienia systemowe przez `{perm:"open", what:"screen"}`).
  case denied

  static func decide(allowed: Bool, askedBefore: Bool, relaunchNeeded: Bool) -> ScreenShotGate {
    if relaunchNeeded { return .relaunch }
    if allowed { return .capture }
    return askedBefore ? .denied : .request
  }
}

/// Teksty natywne zrzutu do czasu wpisu w `Localizable.strings` (klucze w nagłówku pliku i w dzienniku WP2-27).
enum ScreenShotText {
  /// `shot.relaunch.title` (D1-40; ten sam tekst co klucz strony `task.shot.relaunch`, D1 §6.4).
  static var relaunchTitle: String {
    L10n.language == "en" ? "Screenshots will work after modularOS restarts."
      : "Zrzut zadziała po ponownym uruchomieniu modularOS."
  }
}

final class ScreenShot: BoardShooter {
  static let shared = ScreenShot()

  /// Most zrzutu w `BoardBridge` (`__mo.shot = true`, `{shot:"capture"}` → tutaj). Idempotentne.
  static func install() {
    guard BoardBridge.shared.shooter !== shared else { return }
    BoardBridge.shared.shooter = shared
    log("zrzut: most zrzutu ekranu gotowy (Nagrywanie ekranu: \(Permissions.shared.screenCapture().rawValue))")
  }

  /// Wynik pracy w tle.
  enum Outcome {
    case saved(name: String, size: PixelSize, bytes: Int, edge: Int, thumb: String)
    /// `SCStreamError.userDeclined` mimo zgody w `CGPreflightScreenCaptureAccess` — zgoda zmieniona po starcie procesu.
    case declined
    /// `why` = klasa do logu (kody, bajty) — bez ścieżek i nazw.
    case failed(ShotErrorCode, why: String)
  }

  /// Najdłużej tyle trwa zrzucanie (ScreenCaptureKit + kodowanie + zapis), potem `capture-failed` i wolny limit.
  static let captureTimeout: TimeInterval = 15

  private let work = DispatchQueue(label: "moduleONE.capture", qos: .userInitiated)
  private var throttle = CaptureThrottle()
  /// Trwające zrzucanie (żeton: spóźniony wynik po limicie czasu nie odpowiada drugi raz).
  private var inFlight: UUID?
  private var relaunchAsking = false

  private init() {}

  // MARK: BoardShooter

  func capture(rid: String, for view: BoardSurface) {
    let t0 = Touch.now()
    guard let web = BoardBridge.shared.webView(view) else {
      log("zrzut: \(view.rawValue) bez widoku tablicy — pominięty")      // nie ma komu odpowiedzieć
      return
    }
    if inFlight != nil || !throttle.allow(at: t0) {
      log("zrzut: odmowa rate-limited (\(view.rawValue)\(inFlight != nil ? ", poprzedni w toku" : ""))")
      reply(rid, .failed(.rateLimited), to: view, web: web)
      return
    }
    let ps = Permissions.shared
    let gate = ScreenShotGate.decide(allowed: ps.status(.screenRecording).isAllowed,
                                     askedBefore: ps.screenCapture() != .unknown,
                                     relaunchNeeded: ps.screenRelaunchNeeded)
    switch gate {
    case .relaunch:
      log("zrzut: Nagrywanie ekranu zadziała po ponownym uruchomieniu (\(view.rawValue))")
      reply(rid, .failed(.relaunchNeeded), to: view, web: web)
      askRelaunch()
      return
    case .request:
      log("zrzut: pierwsza prośba o Nagrywanie ekranu (gest, \(view.rawValue))")
      ModuleBoardController.shared.suspendForSystemSettings()           // K0-30: monit nie pod panelem modułu
      ps.request(.screenRecording) { _ in BoardWebConfig.refreshCaps() }
      reply(rid, .failed(.screenDenied), to: view, web: web)
      return
    case .denied:
      log("zrzut: odmowa screen-denied — brak zgody Nagrywanie ekranu (\(view.rawValue))")
      reply(rid, .failed(.screenDenied), to: view, web: web)
      BoardWebConfig.refreshCaps()
      return
    case .capture:
      break
    }
    let token = UUID()
    inFlight = token
    if BoardWebConfig.mainIsModule() { log("zrzut: pasek menu na module (Compat) — zrzut pokaże tapetę") }
    DispatchQueue.main.asyncAfter(deadline: .now() + ScreenShot.captureTimeout) { [weak self, weak web] in
      guard let self, self.inFlight == token else { return }
      self.inFlight = nil
      log("zrzut: błąd capture-failed (limit czasu \(Int(ScreenShot.captureTimeout)) s)")
      self.reply(rid, .failed(.captureFailed), to: view, web: web)
    }
    let dir = AppConfig.paths.captures
    ScreenShot.shoot(on: work, excludingPID: ProcessInfo.processInfo.processIdentifier, mainDisplay: CGMainDisplayID(),
                     directory: dir) { [weak self, weak web] outcome in
      DispatchQueue.main.async {
        self?.finish(outcome, token: token, rid: rid, view: view, web: web, directory: dir, t0: t0)
      }
    }
  }

  // MARK: wynik (wątek główny)

  private func finish(_ o: Outcome, token: UUID, rid: String, view: BoardSurface, web: WKWebView?, directory: String,
                      t0: Double) {
    let ms = Int((Touch.now() - t0).rounded())
    guard inFlight == token else {                                      // po limicie czasu: odpowiedź już poszła
      if case let .saved(name, _, _, _, _) = o { ScreenShot.remove(name, directory: directory) }
      log("zrzut: wynik po limicie czasu (\(ms) ms) — pominięty")
      return
    }
    inFlight = nil
    switch o {
    case let .saved(name, size, bytes, edge, thumb):
      guard let web, BoardBridge.shared.webView(view) === web else {
        ScreenShot.remove(name, directory: directory)
        log("zrzut: widok \(view.rawValue) zniknął w trakcie — plik usunięty (\(ms) ms)")
        return
      }
      guard BoardBridge.shared.registerShot(name, author: view) else {
        ScreenShot.remove(name, directory: directory)
        log("zrzut: błąd write-failed (ewidencja odrzuciła nazwę, \(ms) ms)")
        reply(rid, .failed(.writeFailed), to: view, web: web)
        return
      }
      log("zrzut: gotowy (\(view.rawValue), krawędź \(edge), \(size.width)×\(size.height) px, \(bytes) B, \(ms) ms)")
      reply(rid, .ok(name: name, size: size, bytes: bytes, thumb: thumb), to: view, web: web)
    case .declined:
      Permissions.shared.markScreenRelaunchNeeded()
      BoardWebConfig.refreshCaps()
      log("zrzut: system odmówił mimo zgody — Nagrywanie ekranu po ponownym uruchomieniu (\(ms) ms)")
      reply(rid, .failed(.relaunchNeeded), to: view, web: web)
      askRelaunch()
    case let .failed(code, why):
      log("zrzut: błąd \(code.rawValue) (\(why), \(ms) ms)")
      reply(rid, .failed(code), to: view, web: web)
    }
  }

  /// `window.__moShot(e)` w widoku-autorze (pierwszeństwo: widok, który poprosił, póki żyje).
  private func reply(_ rid: String, _ r: ShotReply.Result, to view: BoardSurface, web: WKWebView?) {
    BoardBridge.shared.send(ShotReply(rid: rid, result: r).script, to: view, view: web)
  }

  // MARK: ponowne uruchomienie (D1-40)

  /// Bez zadań i decyzji w toku → od razu; inaczej okno z licznikiem. Jedno pytanie naraz.
  private func askRelaunch() {
    guard !relaunchAsking else { return }
    relaunchAsking = true
    let go: () -> Void = { [weak self] in
      Relaunch.now(reason: .screenRecording, askIfBusy: false) { ok in
        if !ok { self?.relaunchAsking = false }
      }
    }
    guard let probe = Relaunch.busyProbe else { go(); return }           // bez nadzorcy demona nic nie jest w toku
    let intent = WindowRegistry.shared.intent()
    probe { [weak self] snap in
      DispatchQueue.main.async {
        var now = snap.total == 0
        if !now { WindowRegistry.shared.raising(intent) { now = ScreenShot.confirmRelaunch(snap) } }
        if now { go(); return }
        self?.relaunchAsking = false
        log("zrzut: ponowne uruchomienie odłożone (praca w toku)")
      }
    }
  }

  /// „Zrzut zadziała po ponownym uruchomieniu moduleONE” + „N zadań w toku zostanie przerwanych” (D1-40). true = teraz.
  private static func confirmRelaunch(_ s: BusySnapshot) -> Bool {
    let a = NSAlert()
    a.messageText = ScreenShotText.relaunchTitle
    a.informativeText = L10n.busyDescription(s)
    a.addButton(withTitle: L10n.t("relaunch.busy.confirm", "Restart"))
    a.addButton(withTitle: L10n.t("common.cancel", "Cancel"))
    return Modals.run(a, .screenshotRelaunch) == .alertFirstButtonReturn
  }

  // MARK: praca w tle (ScreenCaptureKit, ImageIO, zapis)

  /// Kroki 3–6 z nagłówka na kolejce `queue`; `done` raz, z kolejki `queue`.
  static func shoot(on queue: DispatchQueue, excludingPID pid: pid_t, mainDisplay: CGDirectDisplayID, directory: String,
                    done: @escaping (Outcome) -> Void) {
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
      queue.async {
        guard let content else { done(failure(error, fallback: .captureFailed, step: "content")); return }
        guard let display = content.displays.first(where: { $0.displayID == mainDisplay }) else {
          done(.failed(.noDisplay, why: "brak ekranu z paskiem menu (\(content.displays.count) ekranów)"))
          return
        }
        let filter = ownFreeFilter(display: display, content: content, pid: pid)
        let scale = CGFloat(filter.pointPixelScale)
        let px = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        guard let size = CaptureLogic.fitLongEdge(px, max: CaptureLogic.longEdges[0]) else {
          done(.failed(.noDisplay, why: "ekran bez wymiarów"))
          return
        }
        let cfg = SCStreamConfiguration()
        cfg.width = size.width
        cfg.height = size.height
        cfg.showsCursor = false
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { image, error in
          queue.async {
            guard let image else { done(failure(error, fallback: .captureFailed, step: "capture")); return }
            done(encodeAndWrite(image, directory: directory))
          }
        }
      }
    }
  }

  /// Ekran bez okien tego procesu: wykluczenie całej aplikacji (także okien, które pojawią się w trakcie), a gdy
  /// aplikacji nie ma na liście (żadnego okna na ekranie) — wykluczenie jej okien z listy (zwykle pustej).
  static func ownFreeFilter(display: SCDisplay, content: SCShareableContent, pid: pid_t) -> SCContentFilter {
    let own = content.applications.filter { $0.processID == pid }
    let filter = own.isEmpty
      ? SCContentFilter(display: display, excludingWindows: content.windows.filter { $0.owningApplication?.processID == pid })
      : SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
    if #available(macOS 14.2, *) { filter.includeMenuBar = true }      // domyślnie i tak YES dla filtra „excluding”
    return filter
  }

  /// `SCStreamError.userDeclined` → `declined` (zgoda zmieniona po starcie), inne → kod `fallback` z klasą błędu.
  static func failure(_ error: Error?, fallback: ShotErrorCode, step: String) -> Outcome {
    guard let e = error as NSError? else { return .failed(fallback, why: "\(step): brak wyniku") }
    if e.domain == SCStreamErrorDomain && e.code == SCStreamError.Code.userDeclined.rawValue { return .declined }
    let domain = e.domain == SCStreamErrorDomain ? "SCStreamError" : "błąd"
    return .failed(fallback, why: "\(step): \(domain) \(e.code)")
  }

  /// PNG ≤ `CaptureLogic.maxBytes` (1568 → 1280 → 1024 px), zapis atomowy i miniatura.
  static func encodeAndWrite(_ shot: CGImage, directory: String) -> Outcome {
    let original = CGSize(width: shot.width, height: shot.height)
    var image = shot
    var edge = CaptureLogic.longEdges[0]
    guard var png = pngData(image) else { return .failed(.captureFailed, why: "png") }
    while true {
      switch CaptureLogic.afterEncoding(edge: edge, bytes: png.count) {
      case .accept:
        let size = PixelSize(width: image.width, height: image.height)
        guard let thumb = thumbnail(image) else { return .failed(.captureFailed, why: "miniatura") }
        switch write(png, directory: directory) {
        case let .success(name): return .saved(name: name, size: size, bytes: png.count, edge: edge, thumb: thumb)
        case let .failure(f): return .failed(.writeFailed, why: f.logClass)
        }
      case let .retry(next):
        guard let s = CaptureLogic.fitLongEdge(original, max: next) else { return .failed(.captureFailed, why: "rozmiar") }
        edge = next
        if s == PixelSize(width: image.width, height: image.height) { continue }   // ujęcie już mniejsze niż krawędź
        guard let smaller = scaled(shot, to: s), let p = pngData(smaller) else {
          return .failed(.captureFailed, why: "zmniejszenie do \(next) px")
        }
        image = smaller
        png = p
      case .tooBig:
        return .failed(.tooBig, why: "PNG \(png.count) B przy \(edge) px")
      }
    }
  }

  // MARK: ImageIO / CoreGraphics

  static func pngData(_ image: CGImage) -> Data? {
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, image, nil)
    return CGImageDestinationFinalize(d) ? out as Data : nil
  }

  static func jpegData(_ image: CGImage, quality: Double) -> Data? {
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    return CGImageDestinationFinalize(d) ? out as Data : nil
  }

  /// Obraz w rozmiarze `s` (interpolacja wysokiej jakości, przestrzeń barw źródła albo sRGB, bez kanału alfa).
  static func scaled(_ image: CGImage, to s: PixelSize) -> CGImage? {
    let spaces = [image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }, CGColorSpace(name: CGColorSpace.sRGB)]
    for case let space? in spaces {
      guard let ctx = CGContext(data: nil, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: s.width, height: s.height))
      if let out = ctx.makeImage() { return out }
    }
    return nil
  }

  /// `data:image/jpeg;base64,…` — długa krawędź 360 px, JPEG 0,7 (D1 §4.1).
  static func thumbnail(_ image: CGImage) -> String? {
    guard let s = CaptureLogic.fitLongEdge(CGSize(width: image.width, height: image.height), max: CaptureLogic.thumbnailLongEdge),
          let small = s == PixelSize(width: image.width, height: image.height) ? image : scaled(image, to: s),
          let jpeg = jpegData(small, quality: CaptureLogic.thumbnailQuality) else { return nil }
    return "data:image/jpeg;base64," + jpeg.base64EncodedString()
  }

  // MARK: zapis atomowy (D1 §4.2)

  /// Błąd zapisu jako klasa do logu (errno), bez ścieżki.
  enum WriteFailure: Error, Equatable {
    case notDirectory
    case directory(Int32)
    case open(Int32)
    case write(Int32)
    case rename(Int32)
    case name

    var logClass: String {
      switch self {
      case .notDirectory: return "captures nie jest katalogiem"
      case let .directory(e): return "katalog errno \(e)"
      case let .open(e): return "open errno \(e)"
      case let .write(e): return "write errno \(e)"
      case let .rename(e): return "rename errno \(e)"
      case .name: return "nazwa"
      }
    }
  }

  /// `<katalog>/.<name>.png.tmp` (0600) → `<katalog>/<name>.png` bez nadpisania; katalog 0700, gdy go nie ma.
  /// Zwraca nazwę bez rozszerzenia (K0-21a). Kolizja nazwy (ten sam czas i końcówka) → jedna nowa próba.
  static func write(_ data: Data, directory dir: String) -> Result<String, WriteFailure> {
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: dir, isDirectory: &isDir) {
      guard isDir.boolValue else { return .failure(.notDirectory) }
    } else {
      do {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
      } catch {
        return .failure(.directory(Int32((error as NSError).code)))
      }
    }
    for attempt in 0..<2 {
      guard let name = CaptureLogic.newName(), let tmpName = CaptureLogic.tempFileName(name),
            let final = CaptureLogic.path(directory: dir, name: name) else { return .failure(.name) }
      let tmp = (dir as NSString).appendingPathComponent(tmpName)
      let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      if fd < 0 {
        let e = errno
        if e == EEXIST && attempt == 0 { continue }
        return .failure(.open(e))
      }
      _ = fchmod(fd, 0o600)                                              // umask nie dokłada bitów, ale jawnie 0600
      if let e = writeAll(fd, data) {
        close(fd)
        unlink(tmp)
        return .failure(.write(e))
      }
      if close(fd) != 0 {
        let e = errno
        unlink(tmp)
        return .failure(.write(e))
      }
      if renamex_np(tmp, final, UInt32(RENAME_EXCL)) != 0 {
        let e = errno
        unlink(tmp)
        if e == EEXIST && attempt == 0 { continue }
        return .failure(.rename(e))
      }
      return .success(name)
    }
    return .failure(.rename(EEXIST))
  }

  /// Cały bufor do deskryptora; nil = OK, inaczej errno.
  private static func writeAll(_ fd: Int32, _ data: Data) -> Int32? {
    data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> Int32? in
      guard var p = buf.baseAddress else { return nil }
      var left = buf.count
      while left > 0 {
        let n = Darwin.write(fd, p, left)
        if n < 0 {
          if errno == EINTR { continue }
          return errno
        }
        left -= n
        p += n
      }
      return nil
    }
  }

  /// Plik zrzutu, którego nikt nie odbierze (widok zniknął, ewidencja odrzuciła nazwę).
  static func remove(_ name: String, directory: String) {
    guard let path = CaptureLogic.path(directory: directory, name: name) else { return }
    if unlink(path) != 0, errno != ENOENT { log("zrzut: nie usunąłem pliku (errno \(errno))") }
  }
}
