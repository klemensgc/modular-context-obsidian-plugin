// Zrzut ekranu — czysta logika (D1 v2 §4.1–4.4, D1-08…D1-10, D1-42, D1-43; D3 v2 §13.5; K0-21, K0-21a, K0-21b;
// WP2-23 = WP5-9). Bez AppKit i ScreenCaptureKit: wykonanie (`SCScreenshotManager`, ImageIO, zapis) jest
// w `moduleONE/Capture/ScreenShot.swift` (WP2-27) i bierze stąd:
//   · rozmiar zrzutu: długa krawędź 1568 px, przy PNG > 3,5 MiB kolejno 1280 i 1024 px, dalej `too-big` (K0-21b:
//     3 670 016 B — ta sama granica co `CAPTURE_MAX_BYTES` demona);
//   · nazwę: `YYYYMMDD-HHMMSS-xxxxxx` (czas lokalny, 6 znaków `[a-z0-9]` z generatora kryptograficznego) **bez
//     rozszerzenia** — K0-21a (K0 v1.1, rozstrzygnięcie po kontroli K1, nadpisuje propozycję K1 P-4); plik to
//     `captures/<name>.png`, zapis atomowy przez `.<name>.png.tmp` (demon sprząta oba, `captures.ts`);
//   · własność zrzutu między dwoma widokami (D1-42): `{shot:"discard"}`/`{shot:"used"}` tylko od widoku-autora,
//     „Popraw na Macu” (`{task:"handoff"}`) przenosi autora z modułu na okno Maca, niewykorzystany zrzut widoku, który
//     zniknął, idzie do kosza po 60 s (D1-43);
//   · limit 1 zrzut na 2 s na aplikację i odpowiedź `window.__moShot(e)` (D1 §7.7).
import CoreGraphics
import Foundation

public enum CaptureLogic {
  /// Kolejne długie krawędzie (px): 1568 = próg zmniejszania po stronie API (H-D1-21), potem 1280 i 1024.
  public static let longEdges: [Int] = [1568, 1280, 1024]
  /// Największy PNG (K0-21b: 3,5 MiB, jak `CAPTURE_MAX_BYTES` w `core/packages/daemon/src/core/captures.ts`).
  public static let maxBytes = 3_670_016
  /// Rozszerzenie pliku (nazwa go nie zawiera, K0-21a).
  public static let fileExtension = ".png"
  /// Miniatura dla strony: JPEG 0,7, długa krawędź 360 px (D1 §4.1).
  public static let thumbnailLongEdge = 360
  public static let thumbnailQuality = 0.7
  /// Najwyżej jeden zrzut na tyle ms na aplikację (D1 §4.1).
  public static let minIntervalMs: Double = 2_000
  /// Niewykorzystany zrzut widoku, który zniknął, kasowany po tylu ms (D1-43).
  public static let orphanAfterMs: Double = 60_000
  /// Wpis w ewidencji hosta żyje tyle, ile plik u demona (retencja 24 h, K0-21).
  public static let ledgerRetentionMs: Double = 24 * 3_600_000
  /// Znaki końcówki nazwy.
  static let suffixAlphabet: [Character] = Array("abcdefghijklmnopqrstuvwxyz0123456789")

  // MARK: rozmiar

  /// Wymiary zrzutu w px przy długiej krawędzi ≤ `edge` (proporcje zachowane, krótszy bok zaokrąglony w dół, ≥ 1 px):
  /// 1728 × 1117 pt @2x (3456 × 2234 px) → 1568 × 1013. Obraz mieszczący się w krawędzi — bez zmian (zaokrąglony do
  /// całych px). nil dla wymiarów niedodatnich albo nieskończonych.
  public static func fitLongEdge(_ px: CGSize, max edge: Int) -> PixelSize? {
    let w = Double(px.width), h = Double(px.height)
    guard w.isFinite, h.isFinite, w > 0, h > 0, edge > 0 else { return nil }
    let long = max(w, h)
    if long <= Double(edge) {
      return PixelSize(width: max(1, Int(w.rounded())), height: max(1, Int(h.rounded())))
    }
    let short = max(1, Int((min(w, h) * Double(edge) / long + 1e-9).rounded(.down)))
    return w >= h ? PixelSize(width: edge, height: short) : PixelSize(width: short, height: edge)
  }

  /// Co dalej po zakodowaniu PNG przy krawędzi `edge`.
  public enum EncodeOutcome: Equatable, Sendable {
    /// PNG ≤ `maxBytes` — zapisać.
    case accept
    /// Za duży — zrobić zrzut/kodowanie ponownie z tą krawędzią.
    case retry(edge: Int)
    /// Za duży także przy 1024 px → `too-big`.
    case tooBig
  }

  /// 1568 → 1280 → 1024 → `too-big` (granica włącznie: dokładnie `maxBytes` przechodzi, jak u demona).
  public static func afterEncoding(edge: Int, bytes: Int) -> EncodeOutcome {
    if (0...maxBytes).contains(bytes) { return .accept }
    if let next = longEdges.first(where: { $0 < edge }) { return .retry(edge: next) }
    return .tooBig
  }

  // MARK: nazwa (K0-21a)

  /// `CAPTURE_NAME_RE` = `^\d{8}-\d{6}-[a-z0-9]{6}$` (bez `.png`).
  public static func isName(_ s: String) -> Bool { BridgeMessage.isCaptureName(s) }

  /// `YYYYMMDD-HHMMSS-<suffix>` w kalendarzu gregoriańskim i strefie `timeZone` (czas lokalny; niezależnie od kalendarza
  /// użytkownika). nil, gdy `suffix` nie ma 6 znaków `[a-z0-9]` albo rok nie jest czterocyfrowy.
  public static func name(at date: Date, timeZone: TimeZone, suffix: String) -> String? {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    guard let y = c.year, (1000...9999).contains(y), let mo = c.month, let d = c.day,
          let h = c.hour, let mi = c.minute, let s = c.second else { return nil }
    func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
    let n = "\(y)\(two(mo))\(two(d))-\(two(h))\(two(mi))\(two(s))-\(suffix)"
    return isName(n) ? n : nil
  }

  /// 6 znaków `[a-z0-9]` (bez skrzywienia: `randomElement(using:)`). W aplikacji `SystemRandomNumberGenerator`
  /// (na macOS kryptograficzny, `arc4random_buf`); w testach generator wstrzyknięty.
  public static func randomSuffix<G: RandomNumberGenerator>(using g: inout G) -> String {
    String((0..<6).map { _ in suffixAlphabet.randomElement(using: &g)! })
  }

  /// Nowa nazwa zrzutu „teraz” w strefie lokalnej.
  public static func newName(at date: Date = Date(), timeZone: TimeZone = .current) -> String? {
    var g = SystemRandomNumberGenerator()
    return name(at: date, timeZone: timeZone, suffix: randomSuffix(using: &g))
  }

  /// `<name>.png` (jak `captureFile` demona); nil dla złej nazwy (np. z `.png`).
  public static func fileName(_ name: String) -> String? { isName(name) ? name + fileExtension : nil }

  /// `.<name>.png.tmp` — plik zapisu atomowego (0600) w tym samym katalogu, potem `rename` (D1 §4.2).
  public static func tempFileName(_ name: String) -> String? { fileName(name).map { "." + $0 + ".tmp" } }

  /// `<katalog>/<name>.png`; nazwa nigdy z treści wiadomości strony — tylko z `newName` (D1 §7.7).
  public static func path(directory: String, name: String) -> String? {
    fileName(name).map { (directory as NSString).appendingPathComponent($0) }
  }
}

// MARK: - własność zrzutu (D1-42, D1-43)

/// Ewidencja zrzutów hosta: kto jest autorem (widok, który poprosił o zrzut), czy zrzut poszedł do zadania, kiedy
/// autor zniknął. Okno Maca nie skasuje zrzutu modułu i odwrotnie.
public struct ShotLedger: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public internal(set) var author: BoardSurface
    /// `{shot:"used"}` po 200 z `POST /api/tasks` — plik należy już do zadania (sprząta demon).
    public internal(set) var used: Bool
    public let createdAt: Double
    /// Widok-autor zniknął (odłączenie modułu, zamknięcie okna): od tej chwili liczy się `orphanAfterMs`.
    public internal(set) var orphanSince: Double?
  }

  public enum DiscardResult: Equatable, Sendable {
    /// Host kasuje plik (do Kosza nie trzeba — to plik tymczasowy hosta).
    case delete
    /// Zrzut użyty w zadaniu — pliku nie ruszać.
    case keep
    /// Prośba nie od autora albo o nieznany zrzut → odmowa `not-author`.
    case notAuthor
  }

  public private(set) var entries: [String: Entry] = [:]

  public init() {}

  /// Zapisany przez host zrzut widoku `author`; false dla złej nazwy albo już znanej.
  @discardableResult
  public mutating func register(_ name: String, author: BoardSurface, at t: Double) -> Bool {
    guard CaptureLogic.isName(name), entries[name] == nil else { return false }
    entries[name] = Entry(author: author, used: false, createdAt: t, orphanSince: nil)
    return true
  }

  /// Autor zrzutu (do `BridgeRules.decide(…, shotAuthor:)`); nil = nieznany.
  public func author(of name: String) -> BoardSurface? { entries[name]?.author }

  /// `{shot:"discard", name}` od widoku `view` (wyłączenie przełącznika, „Zrób ponownie”, zamknięcie launchera).
  public mutating func discard(_ name: String, by view: BoardSurface) -> DiscardResult {
    guard let e = entries[name], e.author == view else { return .notAuthor }
    if e.used { return .keep }
    entries[name] = nil
    return .delete
  }

  /// `{shot:"used", name}` od widoku `view`; false = nie autor albo nieznany.
  @discardableResult
  public mutating func markUsed(_ name: String, by view: BoardSurface) -> Bool {
    guard var e = entries[name], e.author == view else { return false }
    e.used = true
    entries[name] = e
    return true
  }

  /// „Popraw na Macu” (`{task:"handoff", shotName}`, D1-36): autor moduł → okno Maca. false (zrzut nie przechodzi, szkic
  /// tak), gdy zrzut nieznany, nie należy do modułu albo jest już użyty.
  @discardableResult
  public mutating func handoff(_ name: String) -> Bool {
    guard var e = entries[name], e.author == .module, !e.used else { return false }
    e.author = .window
    e.orphanSince = nil
    entries[name] = e
    return true
  }

  /// Widok zniknął: jego niewykorzystane zrzuty czekają `orphanAfterMs` na kosz (D1-43). Zrzut przekazany wcześniej
  /// `handoff` należy już do okna, więc odłączenie modułu go nie dotyczy.
  public mutating func viewGone(_ view: BoardSurface, at t: Double) {
    for (name, var e) in entries where e.author == view && !e.used && e.orphanSince == nil {
      e.orphanSince = t
      entries[name] = e
    }
  }

  /// Widok wrócił (moduł podłączony ponownie, nowe okno): nie przywraca osieroconych zrzutów — strona i tak straciła
  /// szkic, a nowy widok nie zna ich nazw. Do kosza: niewykorzystane sieroty po `orphanAfterMs`; z ewidencji znikają
  /// też wpisy starsze niż retencja demona (plik i tak zniknął). Zwraca nazwy plików do skasowania.
  public mutating func expired(at t: Double) -> [String] {
    var delete: [String] = []
    for (name, e) in entries {
      if !e.used, let since = e.orphanSince, t - since >= CaptureLogic.orphanAfterMs {
        delete.append(name)
        entries[name] = nil
      } else if t - e.createdAt >= CaptureLogic.ledgerRetentionMs {
        entries[name] = nil
      }
    }
    return delete.sorted()
  }
}

/// Najwyżej jeden zrzut na `CaptureLogic.minIntervalMs` na aplikację (D1 §4.1); zegar wstrzyknięty (ms).
public struct CaptureThrottle: Equatable, Sendable {
  public private(set) var lastAt: Double?

  public init() {}

  /// true = wolno teraz (i zapamiętuje chwilę); false → `rate-limited`. Zegar cofnięty → wolno.
  public mutating func allow(at t: Double) -> Bool {
    if let last = lastAt, t >= last, t - last < CaptureLogic.minIntervalMs { return false }
    lastAt = t
    return true
  }
}

// MARK: - odpowiedź `window.__moShot(e)` i pola `__mo.shot`/`shotInfo` (D1 §7.7)

/// Kod `error` w `__moShot` (D1 §7.7, §11).
public enum ShotErrorCode: String, Sendable, CaseIterable {
  case screenDenied = "screen-denied"
  case relaunchNeeded = "relaunch-needed"
  case noDisplay = "no-display"
  case captureFailed = "capture-failed"
  case tooBig = "too-big"
  case writeFailed = "write-failed"
  case rateLimited = "rate-limited"
  case noGesture = "no-gesture"
  case untrustedServer = "untrusted-server"
  case notAuthor = "not-author"
}

/// `window.__moShot({rid, ok, name?, w?, h?, bytes?, thumb?, error?})`.
public struct ShotReply: Equatable, Sendable {
  public enum Result: Equatable, Sendable {
    /// `thumb` = `data:image/jpeg;base64,…` (miniatura; strona nie dostaje pliku).
    case ok(name: String, size: PixelSize, bytes: Int, thumb: String)
    case failed(ShotErrorCode)
  }

  public let rid: String
  public let result: Result

  public init(rid: String, result: Result) {
    self.rid = rid
    self.result = result
  }

  public var payload: [String: Any] {
    switch result {
    case let .ok(name, size, bytes, thumb):
      return ["rid": rid, "ok": true, "name": name, "w": size.width, "h": size.height, "bytes": bytes, "thumb": thumb]
    case let .failed(code):
      return ["rid": rid, "ok": false, "error": code.rawValue]
    }
  }

  public var script: String? { HostScript.call(.moShot, payload) }
}

/// `__mo.shot` i `__mo.shotInfo` (D1 §7.7, D3 §3.5).
public struct ShotInfo: Equatable, Sendable {
  /// Zgoda Nagrywanie ekranu dla moduleONE.
  public enum Permission: String, Sendable, CaseIterable {
    case granted, denied, unknown
  }

  public let permission: Permission
  /// Compat: ekran modułu jest ekranem głównym → zrzut pokaże tapetę (K0-21).
  public let mainIsModule: Bool
  /// Zgoda nadana, działa po ponownym uruchomieniu (D1-40).
  public let relaunchNeeded: Bool

  public init(permission: Permission, mainIsModule: Bool, relaunchNeeded: Bool) {
    self.permission = permission
    self.mainIsModule = mainIsModule
    self.relaunchNeeded = relaunchNeeded
  }

  /// `{shot, shotInfo:{permission, mainIsModule, relaunchNeeded}}`; `available` = host umie robić zrzuty (przełącznik
  /// widoczny; brak zgody go tylko wygasza).
  public func fields(available: Bool) -> [String: Any] {
    ["shot": available,
     "shotInfo": ["permission": permission.rawValue, "mainIsModule": mainIsModule, "relaunchNeeded": relaunchNeeded]]
  }
}
