// Autopilot Glauki, etap 1, pakiet F3-APP (projekt §2 stan 1b, „Co trafia na zrzut”; §10 „Treść zrzutu”): zrzut po
// skrócie „Look” (⌥V). Docelowo okno na wierzchu (`SCContentFilter(desktopIndependentWindow:)`, okno wybrane z
// `CGWindowListCopyWindowInfo` w kolejności od przodu, warstwa 0, nie z procesu modularOS); gdy się nie da — ekran główny
// bez okien aplikacji (`ScreenShot.ownFreeFilter`). Zapis jak w `ScreenShot` (`encodeAndWrite`: nazwa z
// `CaptureLogic.newName`, katalog zrzutów, 0600, atomowo), miniatura w pamięci (CGImage, bez pliku). Tekst ze zrzutu
// zawsze lokalnie przez Vision (plan B dla modelu, tryb bez obrazu, wejście reguł sekretów `GlaukaLookPolicy`).
// Brak zgody na nagrywanie ekranu = `.noPermission` (zdanie i przycisk do Ustawień), NIGDY prośba systemowa w pętli.
// Log tylko klasami i liczbami (`glauka.look …`): bez nazwy pliku, okna, programu i tekstu.
import AppKit
import ImageIO
import MOCore
import ScreenCaptureKit
import Vision

struct GlaukaLookShot {
  /// Nazwa pliku w katalogu zrzutów (bez rozszerzenia, K0-21a).
  var name: String
  var thumb: CGImage?
  var text: String
  var frontApp: String?
  /// Co trafiło na zrzut (punkty ekranu, y w górę) — rogi.
  var rect: CGRect
  /// true = ekran główny zamiast okna.
  var wholeScreen: Bool
}

enum GlaukaLookFailure: Error, Equatable {
  case noPermission
  case passwordManager
  case failed(String)

  var sentence: String {
    switch self {
    case .noPermission: return "Glauka needs Screen Recording to look. Turn it on in Settings."
    case .passwordManager: return GlaukaLookPolicy.refuseSentence
    case .failed: return "I couldn't take the shot."
    }
  }
}

enum GlaukaLook {
  private static let work = DispatchQueue(label: "moduleONE.glauka.look", qos: .userInitiated)

  /// Okno na wierzchu spoza procesu `ownPID` (id okna, program, ramka w punktach ekranu z y w dół — jak CGWindow).
  static func frontWindow(ownPID: pid_t) -> (id: CGWindowID, pid: pid_t, bounds: CGRect)? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] else { return nil }
    // Wybór okna: `GlaukaLookFront.pick` (MOCore, test) — nigdy okno własnego procesu, więc okna Glauki widoczne
    // dla zrzutów innych programów i tak nie trafiają do jej własnego zrzutu.
    let windows: [GlaukaLookFront.Window] = list.compactMap { w in
      guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
            let id = w[kCGWindowNumber as String] as? CGWindowID,
            let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
      return GlaukaLookFront.Window(id: id, pid: pid, layer: w[kCGWindowLayer as String] as? Int ?? -1,
                                    alpha: w[kCGWindowAlpha as String] as? Double ?? 1,
                                    bounds: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0))
    }
    guard let w = GlaukaLookFront.pick(windows, ownPID: ownPID) else { return nil }
    return (w.id, w.pid, w.bounds)
  }

  /// Zrzut + Vision; `done` na wątku głównym.
  static func capture(directory: String, done: @escaping (Result<GlaukaLookShot, GlaukaLookFailure>) -> Void) {
    let t0 = Date()
    guard Permissions.shared.status(.screenRecording).isAllowed, !Permissions.shared.screenRelaunchNeeded else {
      log("glauka.look no-permission")
      done(.failure(.noPermission))
      return
    }
    let own = ProcessInfo.processInfo.processIdentifier
    let front = frontWindow(ownPID: own)
    let bundle = front.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
      ?? NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == own ? nil : $0.bundleIdentifier }
    if GlaukaLookPolicy.isPasswordManager(bundle) {
      log("glauka.look refuse password-manager")
      done(.failure(.passwordManager))
      return
    }
    let mainDisplay = CGMainDisplayID()
    let screenH = NSScreen.screens.first?.frame.height ?? 0
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
      work.async {
        func finish(_ r: Result<GlaukaLookShot, GlaukaLookFailure>) { DispatchQueue.main.async { done(r) } }
        guard let content else {
          finish(.failure(.failed("content \((error as NSError?)?.code ?? 0)")))
          return
        }
        let filter: SCContentFilter
        var rect: CGRect
        var whole = false
        if let f = front, let w = content.windows.first(where: { $0.windowID == f.id }) {
          filter = SCContentFilter(desktopIndependentWindow: w)
          rect = GlaukaLookFront.screenRect(cgBounds: f.bounds, primaryHeight: screenH)
        } else if let d = content.displays.first(where: { $0.displayID == mainDisplay }) {
          filter = ScreenShot.ownFreeFilter(display: d, content: content, pid: own)
          rect = CGRect(x: 0, y: 0, width: CGFloat(d.width), height: CGFloat(d.height))
          whole = true
        } else {
          finish(.failure(.failed("no-display")))
          return
        }
        let scale = CGFloat(filter.pointPixelScale)
        let px = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        guard let size = CaptureLogic.fitLongEdge(px, max: CaptureLogic.longEdges[0]) else {
          finish(.failure(.failed("size")))
          return
        }
        let cfg = SCStreamConfiguration()
        cfg.width = size.width
        cfg.height = size.height
        cfg.showsCursor = false
        if whole { rect = filter.contentRect }
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { image, error in
          work.async {
            guard let image else {
              let declined = (error as NSError?).map { $0.domain == SCStreamErrorDomain && $0.code == SCStreamError.Code.userDeclined.rawValue } ?? false
              finish(.failure(declined ? .noPermission : .failed("capture")))
              return
            }
            let r = store(image, directory: directory, frontApp: bundle, rect: rect, whole: whole)
            if case let .success(s) = r {
              log("glauka.look shot \(whole ? "screen" : "window") \(image.width)x\(image.height) text=\(s.text.count) \(Int(Date().timeIntervalSince(t0) * 1000))ms")
            }
            finish(r)
          }
        }
      }
    }
  }

  /// Zapis (jak `ScreenShot`), miniatura w pamięci i tekst z Vision. Wołane na kolejce roboczej (także z uprzęży).
  static func store(_ image: CGImage, directory: String, frontApp: String?, rect: CGRect, whole: Bool)
    -> Result<GlaukaLookShot, GlaukaLookFailure> {
    switch ScreenShot.encodeAndWrite(image, directory: directory) {
    case let .saved(name, _, _, _, _):
      return .success(GlaukaLookShot(name: name, thumb: thumbnail(image), text: recognizeText(image), frontApp: frontApp,
                                     rect: rect, wholeScreen: whole))
    case .declined:
      return .failure(.noPermission)
    case let .failed(code, _):
      return .failure(.failed("\(code)"))
    }
  }

  static func thumbnail(_ image: CGImage) -> CGImage? {
    guard let s = CaptureLogic.fitLongEdge(CGSize(width: image.width, height: image.height), max: CaptureLogic.thumbnailLongEdge) else { return nil }
    return s == PixelSize(width: image.width, height: image.height) ? image : ScreenShot.scaled(image, to: s)
  }

  /// Tekst ze zrzutu (Vision, lokalnie). Wiersze od góry, do `GlaukaLookPolicy.maxText` znaków.
  static func recognizeText(_ image: CGImage) -> String {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    req.recognitionLanguages = ["en-US", "pl-PL"]
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    guard (try? handler.perform([req])) != nil, let obs = req.results else { return "" }
    let lines = obs.sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }.compactMap { $0.topCandidates(1).first?.string }
    return GlaukaLookPolicy.clipText(lines.joined(separator: "\n"))
  }

  /// × na miniaturze, Esc, odpowiedź modelu albo porzucenie szkicu: plik zrzutu kasowany (§10).
  static func discard(_ name: String?, directory: String) {
    guard let name else { return }
    ScreenShot.remove(name, directory: directory)
  }

  static func openScreenSettings() {
    Permissions.shared.openSettings(.screenRecording)
  }
}
