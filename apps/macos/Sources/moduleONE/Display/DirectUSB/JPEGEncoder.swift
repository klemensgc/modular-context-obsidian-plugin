// Koder klatek DirectUSB (D3 v2 §8.5, K0-35b, K0-35d, K0-36; WP2-20): własna kolejka kodowania nad rdzeniem
// `MOCore/Display/FrameScheduler.swift` → `FrameJPEG` (normalizacja migawki do dokładnie 720 × 720 px, ImageIO
// q 0,6 → baseline SOF0 4:2:0, bez metadanych, walidacja `JPEGFrameCheck`: SOI/EOI, SOF0, 720 × 720, 2×2, ≤ 4 MiB;
// APPn dopuszczalne, K0-35d) i skrót klatki `FrameDigest` (SHA-256 bajtów JPEG — identyczność dla `FrameScheduler`).
// Rdzeń jest w MOCore, bo `JPEGEncoderTests` (MOCoreTests) linkują tylko MOCore — tu zostaje to, co wiąże go z
// aplikacją: kolejka poza wątkiem głównym, czas kodowania do pomiaru HW-13 i klatka „ambient” liczona raz.
// Jedno kodowanie w toku pilnuje `FrameScheduler` (migawka + kodowanie = jedna klatka w przygotowaniu). Bez logów
// treści: wynik to bajty JPEG dla transportu, w dzienniku tylko klasy błędów (`FrameJPEG.Failure`).
import CoreGraphics
import Foundation
import MOCore

final class JPEGEncoder {
  /// Klatka gotowa do `sendFrame` + skrót + czas kodowania (normalizacja, ImageIO, walidacja, SHA-256).
  struct Output {
    let frame: EncodedFrame
    let digest: FrameDigest
    let encodeMs: Double
  }

  let panel: PixelSize
  let quality: Double
  private let queue = DispatchQueue(label: "com.receptionos.moduleone.directusb.jpeg", qos: .userInitiated)
  private var ambientCache: EncodedFrame?

  init(profile: DeviceProfile = .moduleONE) {
    panel = profile.panelPixels
    quality = profile.jpegQuality
  }

  /// Kodowanie na własnej kolejce; wynik na wątku głównym.
  func encode(_ image: CGImage, completion: @escaping (Result<Output, FrameJPEG.Failure>) -> Void) {
    let (panel, quality) = (self.panel, self.quality)
    queue.async {
      let t0 = DispatchTime.now().uptimeNanoseconds
      let result: Result<Output, FrameJPEG.Failure>
      do {
        let jpeg = try FrameJPEG.encode(image, panel: panel, quality: quality)
        let digest = FrameDigest(of: jpeg)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000
        result = .success(Output(frame: EncodedFrame(jpeg: jpeg, pixels: panel), digest: digest, encodeMs: ms))
      } catch let f as FrameJPEG.Failure {
        result = .failure(f)
      } catch {
        result = .failure(.encoder)
      }
      DispatchQueue.main.async { completion(result) }
    }
  }

  /// Klatka „ambient” przy blokadzie ekranu (czarna, bez treści — D3 §3.7), liczona raz na wątku głównym (~1 ms).
  var ambient: EncodedFrame? {
    if let a = ambientCache { return a }
    guard let jpeg = try? FrameJPEG.ambientFrame(panel: panel, quality: quality) else { return nil }
    let f = EncodedFrame(jpeg: jpeg, pixels: panel)
    ambientCache = f
    return f
  }
}
