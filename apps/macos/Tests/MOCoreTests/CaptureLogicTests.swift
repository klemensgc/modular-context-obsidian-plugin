// Zrzut ekranu (D1 v2 §4.1–4.4, §9.2, D1-08, D1-42, D1-43; K0-21, K0-21a, K0-21b; WP2-23): `fitLongEdge`
// (1728 × 1117 pt @2x → 1568 × 1013 px; pion; mały bez zmian; dzielenie dokładne), krawędzie 1568 → 1280 → 1024 →
// `too-big` przy PNG > 3,5 MiB, nazwa bez rozszerzenia = wektor wspólny z `captures.test.ts` demona (K0-21a, nie K1 P-4),
// własność zrzutu (`discard` od nie-autora → `not-author`, `handoff` zmienia autora, sieroty po 60 s), limit 1 na 2 s
// i odpowiedź `__moShot` jako literał JS. WP2-27: kolejne rozmiary małego ekranu i miniatura, PNG/JPEG z ImageIO zgodne
// z demonem (sygnatura `captures.ts`), odpowiedź z miniaturą realnego rozmiaru (kontrakt źródła `ScreenShot.swift`:
// `ScreenShotContractTests`).
import CoreGraphics
import Foundation
import ImageIO
import MOCore
import Testing

/// Deterministyczny generator do testów (SplitMix64).
private struct SplitMix64: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// `NAME` z `core/packages/daemon/src/core/captures.test.ts` (wektor wspólny z testem demona: dzień zmiany czasu, CET).
private let coreName = "20261025-213512-k3f9qz"
/// Lista odrzuconych nazw z tego samego testu demona (K0-21a: z `.png` też odrzucona).
private let coreBadNames = ["\(coreName).png", "\(coreName).jpg", "20261025-213512-K3F9QZ", "2026102-213512-k3f9qz", "20261025-21351-k3f9qz",
                            "20261025-213512-k3f9q", "20261025-213512-k3f9qzz", "20261025_213512_k3f9qz", "../\(coreName)", "\(coreName)/x",
                            " \(coreName)", "\(coreName)\n", ""]

private func px(_ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: w, height: h) }

/// Ewidencja i limit w klasach: makro `#expect` nie przyjmuje wywołań `mutating` na wartości.
private final class LedgerRef {
  private var v = ShotLedger()
  @discardableResult func register(_ n: String, author: BoardSurface, at t: Double) -> Bool { v.register(n, author: author, at: t) }
  func author(of n: String) -> BoardSurface? { v.author(of: n) }
  func discard(_ n: String, by s: BoardSurface) -> ShotLedger.DiscardResult { v.discard(n, by: s) }
  @discardableResult func markUsed(_ n: String, by s: BoardSurface) -> Bool { v.markUsed(n, by: s) }
  @discardableResult func handoff(_ n: String) -> Bool { v.handoff(n) }
  func viewGone(_ s: BoardSurface, at t: Double) { v.viewGone(s, at: t) }
  func expired(at t: Double) -> [String] { v.expired(at: t) }
  var entries: [String: ShotLedger.Entry] { v.entries }
}

private final class ThrottleRef {
  private var v = CaptureThrottle()
  func allow(at t: Double) -> Bool { v.allow(at: t) }
  var lastAt: Double? { v.lastAt }
}

@Suite struct CaptureLogicTests {
  @Test func staleJakK0_21IDemon() {
    #expect(CaptureLogic.longEdges == [1568, 1280, 1024])
    #expect(CaptureLogic.maxBytes == 3_670_016 && CaptureLogic.maxBytes == Int(3.5 * 1024 * 1024))   // K0-21b
    #expect(CaptureLogic.fileExtension == ".png")
    #expect(CaptureLogic.thumbnailLongEdge == 360 && CaptureLogic.thumbnailQuality == 0.7)
    #expect(CaptureLogic.minIntervalMs == 2_000 && CaptureLogic.orphanAfterMs == 60_000)
    if let ts = coreFile("packages/daemon/src/core/captures.ts") {
      #expect(ts.contains("export const CAPTURE_MAX_BYTES = 3.5 * 1024 * 1024;"))
      #expect(ts.contains(#"export const CAPTURE_EXT = ".png";"#))
      #expect(ts.contains(#"(?:\\.png)?\\.tmp$"#))                 // `.<name>.png.tmp` sprząta demon
    }
  }

  // MARK: rozmiar

  @Test func fitLongEdgeWektoryD1() throws {
    // Przykładowy ekran 1728 × 1117 pt @2x → 3456 × 2234 px → 1568 × 1013.
    #expect(CaptureLogic.fitLongEdge(px(1728 * 2, 1117 * 2), max: 1568) == PixelSize(width: 1568, height: 1013))
    // Pion.
    #expect(CaptureLogic.fitLongEdge(px(1117 * 2, 1728 * 2), max: 1568) == PixelSize(width: 1013, height: 1568))
    // Mały — bez zmian (także dokładnie na granicy).
    #expect(CaptureLogic.fitLongEdge(px(1200, 800), max: 1568) == PixelSize(width: 1200, height: 800))
    #expect(CaptureLogic.fitLongEdge(px(1568, 1000), max: 1568) == PixelSize(width: 1568, height: 1000))
    // Dzielenie dokładne (bez błędu zaokrąglenia w dół) i kwadrat.
    #expect(CaptureLogic.fitLongEdge(px(3136, 1960), max: 1568) == PixelSize(width: 1568, height: 980))
    #expect(CaptureLogic.fitLongEdge(px(2560, 1600), max: 1280) == PixelSize(width: 1280, height: 800))
    #expect(CaptureLogic.fitLongEdge(px(3000, 3000), max: 1568) == PixelSize(width: 1568, height: 1568))
    // Kolejne krawędzie dla tego samego ekranu.
    #expect(CaptureLogic.fitLongEdge(px(4112, 2658), max: 1280) == PixelSize(width: 1280, height: 827))
    #expect(CaptureLogic.fitLongEdge(px(4112, 2658), max: 1024) == PixelSize(width: 1024, height: 661))
    // Skrajne proporcje: krótszy bok ≥ 1 px.
    #expect(CaptureLogic.fitLongEdge(px(10_000, 1), max: 1568) == PixelSize(width: 1568, height: 1))
    // Złe wejście.
    for bad in [px(0, 100), px(100, 0), px(-5, 10), px(.infinity, 10), px(.nan, 10)] {
      #expect(CaptureLogic.fitLongEdge(bad, max: 1568) == nil)
    }
    #expect(CaptureLogic.fitLongEdge(px(100, 100), max: 0) == nil)
  }

  @Test func fitLongEdgeWlasnosci() {
    var g = SplitMix64(state: 42)
    for _ in 0..<2_000 {
      let w = CGFloat(Int.random(in: 1...8_000, using: &g)), h = CGFloat(Int.random(in: 1...8_000, using: &g))
      for edge in CaptureLogic.longEdges {
        guard let r = CaptureLogic.fitLongEdge(px(w, h), max: edge) else { Issue.record("nil dla \(w)×\(h)"); continue }
        let long = max(r.width, r.height), short = min(r.width, r.height)
        #expect(long == min(edge, Int(max(w, h))))
        #expect(short >= 1 && short <= long)
        #expect((w >= h) == (r.width >= r.height))
        // Proporcje zachowane z dokładnością do 1 px krótszego boku (zaokrąglenie w dół, najmniej 1 px).
        let ideal = Double(min(w, h)) * Double(long) / Double(max(w, h))
        #expect(Double(short) <= max(1, ideal) + 1e-6 && Double(short) > ideal - 1 - 1e-6, "\(w)×\(h) @\(edge)")
      }
    }
  }

  @Test func kolejneKrawedzieIPrzyTooBig() {
    let m = CaptureLogic.maxBytes
    #expect(CaptureLogic.afterEncoding(edge: 1568, bytes: 2_400_000) == .accept)
    #expect(CaptureLogic.afterEncoding(edge: 1568, bytes: m) == .accept)                  // granica włącznie, jak demon
    #expect(CaptureLogic.afterEncoding(edge: 1568, bytes: m + 1) == .retry(edge: 1280))
    #expect(CaptureLogic.afterEncoding(edge: 1280, bytes: m + 1) == .retry(edge: 1024))
    #expect(CaptureLogic.afterEncoding(edge: 1024, bytes: m + 1) == .tooBig)
    #expect(CaptureLogic.afterEncoding(edge: 1024, bytes: 10) == .accept)
    #expect(CaptureLogic.afterEncoding(edge: 4000, bytes: m + 1) == .retry(edge: 1568))
    #expect(CaptureLogic.afterEncoding(edge: 900, bytes: m + 1) == .tooBig)
    // Przebieg: PNG zawsze za duży → 1568, 1280, 1024, too-big (trzy próby, potem koniec).
    var edge = CaptureLogic.longEdges[0], tried: [Int] = []
    while true {
      tried.append(edge)
      guard case let .retry(next) = CaptureLogic.afterEncoding(edge: edge, bytes: m * 2) else { break }
      edge = next
    }
    #expect(tried == [1568, 1280, 1024])
  }

  /// Jak `ScreenShot.encodeAndWrite` (WP2-27) liczy kolejne rozmiary: zawsze od wymiarów ujęcia, a krawędź, której
  /// ujęcie już nie przekracza, nie daje nowego kodowania (mały ekran 1×: 1280 × 800 → dopiero 1024 zmniejsza).
  @Test func krawedzieMalegoEkranuIMiniatura() {
    let big = CaptureLogic.maxBytes + 1
    let screen = px(1280, 800)
    var sizes: [PixelSize] = [], edges: [Int] = []
    var edge = CaptureLogic.longEdges[0]
    var current = CaptureLogic.fitLongEdge(screen, max: edge)!
    sizes.append(current)
    edges.append(edge)
    while case let .retry(next) = CaptureLogic.afterEncoding(edge: edge, bytes: big) {
      edge = next
      edges.append(edge)
      let s = CaptureLogic.fitLongEdge(screen, max: next)!
      if s != current { sizes.append(s); current = s }
    }
    #expect(edges == [1568, 1280, 1024])
    #expect(sizes == [PixelSize(width: 1280, height: 800), PixelSize(width: 1024, height: 640)])
    #expect(CaptureLogic.afterEncoding(edge: 1024, bytes: big) == .tooBig)
    // Miniatura (D1 §4.1): długa krawędź 360 px, mały obraz bez zmian.
    let t = CaptureLogic.thumbnailLongEdge
    #expect(CaptureLogic.fitLongEdge(px(1568, 1013), max: t) == PixelSize(width: 360, height: 232))
    #expect(CaptureLogic.fitLongEdge(px(1013, 1568), max: t) == PixelSize(width: 232, height: 360))
    #expect(CaptureLogic.fitLongEdge(px(1024, 1024), max: t) == PixelSize(width: 360, height: 360))
    #expect(CaptureLogic.fitLongEdge(px(300, 200), max: t) == PixelSize(width: 300, height: 200))
  }

  /// PNG z ImageIO (`public.png`, jak `ScreenShot.pngData`) zaczyna się sygnaturą, którą sprawdza demon
  /// (`captures.ts`: `format`), a miniatura JPEG (`public.jpeg`, jakość `thumbnailQuality`) — znacznikiem SOI.
  @Test func pngIJpegZImageIOZgodneZDemonem() throws {
    let w = 64, h = 40
    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let img = try #require(ctx.makeImage())
    func encode(_ uti: String, _ opts: [CFString: Any]?) -> Data? {
      let out = NSMutableData()
      guard let d = CGImageDestinationCreateWithData(out as CFMutableData, uti as CFString, 1, nil) else { return nil }
      CGImageDestinationAddImage(d, img, opts as CFDictionary?)
      return CGImageDestinationFinalize(d) ? out as Data : nil
    }
    let png = try #require(encode("public.png", nil))
    #expect(Array(png.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    #expect(CaptureLogic.afterEncoding(edge: CaptureLogic.longEdges[0], bytes: png.count) == .accept)
    let jpeg = try #require(encode("public.jpeg", [kCGImageDestinationLossyCompressionQuality: CaptureLogic.thumbnailQuality]))
    #expect(Array(jpeg.prefix(2)) == [0xFF, 0xD8])
    if let ts = coreFile("packages/daemon/src/core/captures.ts") {
      #expect(ts.contains("const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);"))
    }
  }

  // MARK: nazwa (K0-21a)

  @Test func nazwaWektorWspolnyZDemonem() throws {
    // Wektor wspólny: 25.10.2026 20:35:12 UTC = 21:35:12 CET (strefa Europe/Warsaw, po zmianie czasu tego dnia).
    let instant = Date(timeIntervalSince1970: 1_792_960_512)
    #expect(CaptureLogic.name(at: instant, timeZone: TimeZone(identifier: "Europe/Warsaw")!, suffix: "k3f9qz") == coreName)
    #expect(CaptureLogic.name(at: instant, timeZone: TimeZone(secondsFromGMT: 3600)!, suffix: "k3f9qz") == coreName)
    #expect(CaptureLogic.name(at: instant, timeZone: TimeZone(identifier: "UTC")!, suffix: "k3f9qz") == "20261025-203512-k3f9qz")
    #expect(CaptureLogic.isName(coreName))
    #expect(CaptureLogic.fileName(coreName) == "\(coreName).png")
    #expect(CaptureLogic.tempFileName(coreName) == ".\(coreName).png.tmp")
    #expect(CaptureLogic.path(directory: "/d/captures", name: coreName) == "/d/captures/\(coreName).png")   // = captureFile demona
    for bad in coreBadNames {
      #expect(!CaptureLogic.isName(bad) && CaptureLogic.fileName(bad) == nil && CaptureLogic.path(directory: "/d", name: bad) == nil, "\(bad)")
    }
    for bad in ["K3F9QZ", "k3f9q", "k3f9qz!", "k3f9qzz", ""] {
      #expect(CaptureLogic.name(at: instant, timeZone: TimeZone(identifier: "UTC")!, suffix: bad) == nil, "\(bad)")
    }
    // Rok poza czterema cyframi → brak nazwy (nigdy nazwa niezgodna z regexem).
    #expect(CaptureLogic.name(at: Date(timeIntervalSince1970: 300_000_000_000), timeZone: TimeZone(identifier: "UTC")!, suffix: "abcdef") == nil)
    // Zero wiodące w miesiącu, dniu i godzinie.
    #expect(CaptureLogic.name(at: Date(timeIntervalSince1970: 1_767_229_445), timeZone: TimeZone(identifier: "UTC")!, suffix: "000000") == "20260101-010405-000000")
    // Ten sam wektor i lista w teście demona (gdy repo core jest w górę drzewa).
    if let t = coreFile("packages/daemon/src/core/captures.test.ts") {
      #expect(t.contains(#"const NAME = "20261025-213512-k3f9qz";"#))
      #expect(t.contains("assert.equal(captureFile(\"/d/captures\", NAME), `/d/captures/${NAME}.png`);"))
      #expect(t.contains(#"for (const bad of [`${NAME}.png`, `${NAME}.jpg`, "20261025-213512-K3F9QZ", "2026102-213512-k3f9qz", "20261025-21351-k3f9qz","#))
    }
  }

  @Test func losowaKoncowka() {
    var a = SplitMix64(state: 7), b = SplitMix64(state: 7), c = SplitMix64(state: 8)
    let sa = CaptureLogic.randomSuffix(using: &a), sb = CaptureLogic.randomSuffix(using: &b), sc = CaptureLogic.randomSuffix(using: &c)
    #expect(sa == sb && sa != sc && sa.count == 6)
    var g = SplitMix64(state: 1)
    var seen = Set<Character>()
    for _ in 0..<2_000 {
      let s = CaptureLogic.randomSuffix(using: &g)
      #expect(s.utf8.count == 6 && s.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) })
      seen.formUnion(s)
    }
    #expect(seen.count == 36)                                                             // cały alfabet [a-z0-9]
    let n = CaptureLogic.newName()
    #expect(n.map(CaptureLogic.isName) == true)
  }

  // MARK: własność zrzutu (D1-42, D1-43)

  @Test func discardOdNieAutoraIHandoff() {
    let a = "20261026-101500-aaaaaa"
    let l = LedgerRef()
    #expect(l.register(a, author: .module, at: 0))
    #expect(!l.register(a, author: .window, at: 1))                                     // nazwa już znana
    #expect(!l.register("\(a).png", author: .module, at: 0))                            // zła nazwa
    #expect(l.author(of: a) == .module && l.author(of: "20261026-101500-bbbbbb") == nil)
    // Okno nie skasuje zrzutu modułu i odwrotnie.
    #expect(l.discard(a, by: .window) == .notAuthor)
    #expect(l.author(of: a) == .module)
    #expect(!l.markUsed(a, by: .window))
    #expect(l.discard("20261026-101500-bbbbbb", by: .module) == .notAuthor)
    // „Popraw na Macu”: autor moduł → okno.
    #expect(l.handoff(a))
    #expect(l.author(of: a) == .window)
    #expect(!l.handoff(a))                                                               // już nie należy do modułu
    #expect(l.discard(a, by: .module) == .notAuthor)
    #expect(l.discard(a, by: .window) == .delete)
    #expect(l.author(of: a) == nil)
    // Użyty w zadaniu: discard nie kasuje pliku, handoff go nie przenosi.
    let b = "20261026-101501-bbbbbb"
    l.register(b, author: .module, at: 0)
    #expect(l.markUsed(b, by: .module))
    #expect(!l.handoff(b))
    #expect(l.discard(b, by: .module) == .keep)
    #expect(l.author(of: b) == .module)
    #expect(!l.handoff("20261026-101502-cccccc"))
  }

  @Test func sierotaPo60sOdlaczeniaModulu() {
    let a = "20261026-101500-aaaaaa", b = "20261026-101501-bbbbbb", c = "20261026-101502-cccccc", d = "20261026-101503-dddddd"
    let l = LedgerRef()
    l.register(a, author: .module, at: 0)          // niewykorzystany zrzut modułu
    l.register(b, author: .window, at: 0)          // zrzut okna
    l.register(c, author: .module, at: 0)          // przekazany na okno przed odłączeniem
    l.register(d, author: .module, at: 0)          // użyty w zadaniu
    l.handoff(c)
    l.markUsed(d, by: .module)
    l.viewGone(.module, at: 1_000)
    l.viewGone(.module, at: 30_000)                // ponowne zniknięcie nie przesuwa odliczania
    #expect(l.expired(at: 60_999) == [])
    #expect(l.expired(at: 61_000) == [a])
    #expect(l.author(of: a) == nil && l.author(of: b) == .window && l.author(of: c) == .window && l.author(of: d) == .module)
    #expect(l.expired(at: 200_000) == [])
    // Po retencji demona (24 h) wpisy znikają z ewidencji bez kasowania (plik sprząta demon).
    #expect(l.expired(at: CaptureLogic.ledgerRetentionMs) == [])
    #expect(l.entries.isEmpty)
    // Zniknięcie okna dotyczy tylko zrzutów okna.
    l.register(a, author: .window, at: 0)
    l.register(b, author: .module, at: 0)
    l.viewGone(.window, at: 0)
    #expect(l.expired(at: 60_000) == [a] && l.author(of: b) == .module)
  }

  @Test func limitJedenZrzutNa2s() {
    let t = ThrottleRef()
    #expect(t.allow(at: 10_000))
    #expect(!t.allow(at: 11_999))
    #expect(t.allow(at: 12_000))
    #expect(!t.allow(at: 12_001))
    #expect(t.allow(at: 5_000))                                                           // zegar cofnięty → wolno
    #expect(t.lastAt == 5_000)
  }

  // MARK: odpowiedź __moShot i pola __mo (D1 §7.7)

  @Test func odpowiedzShotJakoLiteralJS() throws {
    let ok = ShotReply(rid: "abcdefgh", result: .ok(name: coreName, size: PixelSize(width: 1568, height: 1013), bytes: 2_400_000,
                                                   thumb: "data:image/jpeg;base64,/9j/4AAQ+/=="))
    let o = try #require(pageArgument(ok.script, function: "__moShot"))
    #expect(o["rid"] as? String == "abcdefgh" && o["ok"] as? Bool == true && o["name"] as? String == coreName)
    #expect((o["w"] as? NSNumber)?.intValue == 1568 && (o["h"] as? NSNumber)?.intValue == 1013 && (o["bytes"] as? NSNumber)?.intValue == 2_400_000)
    #expect(o["thumb"] as? String == "data:image/jpeg;base64,/9j/4AAQ+/==")
    #expect(Set(o.keys) == ["rid", "ok", "name", "w", "h", "bytes", "thumb"])
    for code in ShotErrorCode.allCases {
      let f = try #require(pageArgument(ShotReply(rid: "abcdefgh", result: .failed(code)).script, function: "__moShot"))
      #expect(f["ok"] as? Bool == false && f["error"] as? String == code.rawValue && f["name"] == nil)
    }
    #expect(ShotErrorCode.allCases.map(\.rawValue) == ["screen-denied", "relaunch-needed", "no-display", "capture-failed", "too-big",
                                                       "write-failed", "rate-limited", "no-gesture", "untrusted-server", "not-author"])
    let info = ShotInfo(permission: .denied, mainIsModule: true, relaunchNeeded: false).fields(available: true)
    let mo = try #require(pageArgument(HostScript.call(.moCaps, info), function: "__moCaps"))
    #expect(mo["shot"] as? Bool == true)
    let si = try #require(mo["shotInfo"] as? [String: Any])
    #expect(si["permission"] as? String == "denied" && si["mainIsModule"] as? Bool == true && si["relaunchNeeded"] as? Bool == false)
  }

  /// Odpowiedź z miniaturą realnego rozmiaru (JPEG 360 px ≈ 20–60 KB → base64 do ~80 KB) i znakami base64 `+`, `/`, `=`
  /// przechodzi jako jeden literał JS bez zmian (`ScreenShot` wysyła ją przez `BoardBridge.send`).
  @Test func odpowiedzZMiniaturaRealnegoRozmiaru() throws {
    var g = SplitMix64(state: 2027)
    let raw = Data((0..<60_000).map { _ in UInt8.random(in: 0...255, using: &g) })
    let thumb = "data:image/jpeg;base64," + raw.base64EncodedString()
    #expect(thumb.contains("+") && thumb.contains("/") && thumb.count > 80_000)
    let r = ShotReply(rid: "abcdefgh12345678", result: .ok(name: coreName, size: PixelSize(width: 1280, height: 827),
                                                          bytes: CaptureLogic.maxBytes, thumb: thumb))
    let o = try #require(pageArgument(r.script, function: "__moShot"))
    #expect(o["thumb"] as? String == thumb)
    #expect((o["bytes"] as? NSNumber)?.intValue == CaptureLogic.maxBytes)
    #expect((o["w"] as? NSNumber)?.intValue == 1280 && (o["h"] as? NSNumber)?.intValue == 827)
  }
}
