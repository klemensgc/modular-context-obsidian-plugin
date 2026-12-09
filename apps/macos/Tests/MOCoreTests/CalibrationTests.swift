// Kalibracja dotyku (WP2-03, D3 v2 §3.9, §14.2): mapowanie surowych współrzędnych, wyliczenie z 4 rogów (także
// zamienione osie i odbity panel), plik JSON (ten sam format co config/ekranik-kalibracja.json) i trasa dotyku
// w trybie kalibracji (punkt = przyłożenie palca, zaliczany przy oderwaniu). Wyniki metod `mutating` najpierw
// do stałych (makro #expect ich nie woła).
import Foundation
import MOCore
import Testing

/// Surowe punkty, które dałby panel o kalibracji `c` przy stuknięciach dokładnie w cele (odwrotność `map`).
private func rawCorners(_ c: Calibration) -> [(Double, Double)] {
  Calibration.targets.map { u, v in
    let a = c.x0 + u * (c.x1 - c.x0), b = c.y0 + v * (c.y1 - c.y0)
    return c.swap ? (b, a) : (a, b)
  }
}

private func prawie(_ a: Calibration?, _ b: Calibration, tol: Double = 1e-9) -> Bool {
  guard let a else { return false }
  return a.swap == b.swap && abs(a.x0 - b.x0) < tol && abs(a.x1 - b.x1) < tol && abs(a.y0 - b.y0) < tol && abs(a.y1 - b.y1) < tol
}

private func prawie(_ p: (Double, Double), _ q: (Double, Double), tol: Double = 1e-9) -> Bool {
  abs(p.0 - q.0) < tol && abs(p.1 - q.1) < tol
}

/// Domyślna kalibracja z repo (config/ekranik-kalibracja.json), ścieżka od tego pliku testu.
private let repoCalibrationFile = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .appendingPathComponent("config/ekranik-kalibracja.json").path

@Suite struct CalibrationTests {
  @Test func bezPlikuZakresyZDeskryptoraHID() {
    let c = Calibration()
    #expect(c == Calibration(x0: 0, x1: 16383, y0: 0, y1: 9599, swap: false))
    #expect(prawie(c.map(rx: 0, ry: 0), (0, 0)))
    #expect(prawie(c.map(rx: 16383, ry: 9599), (1, 1)))
    #expect(prawie(c.map(rx: 16383 / 2, ry: 9599 / 2), (0.5, 0.5)))
    #expect(prawie(c.map(rx: -100, ry: 20000), (0, 1)))               // poza zakresem → przycięte do 0…1
  }

  @Test func zamianaOsiWMapowaniu() {
    let c = Calibration(x0: 0, x1: 100, y0: 0, y1: 200, swap: true)
    #expect(prawie(c.map(rx: 50, ry: 25), (0.25, 0.25)))               // x z surowego y, y z surowego x
    #expect(prawie(Calibration(x0: 0, x1: 100, y0: 0, y1: 200, swap: false).map(rx: 50, ry: 25), (0.5, 0.125)))
  }

  @Test func czteryRogiOdtwarzajaKalibracje() {
    let wzor = Calibration(x0: -40.5, x1: 16340.25, y0: 80.125, y1: 9690.75, swap: false)
    let c = Calibration.fromCorners(rawCorners(wzor))
    #expect(prawie(c, wzor))
    // Stuknięcie w cel trafia w ułamki celu.
    for (raw, t) in zip(rawCorners(wzor), Calibration.targets) { #expect(prawie(c!.map(rx: raw.0, ry: raw.1), t)) }
  }

  @Test func zamienioneOsieWykrytePoPierwszymBoku() {
    let wzor = Calibration(x0: 500, x1: 9000, y0: 300, y1: 15800, swap: true)
    let raw = rawCorners(wzor)
    #expect(abs(raw[1].1 - raw[0].1) > abs(raw[1].0 - raw[0].0))      // lewy górny → prawy górny: rośnie surowe y
    #expect(prawie(Calibration.fromCorners(raw), wzor))
  }

  @Test func odbityPanelDajeOdwroconyZakres() {
    let wzor = Calibration(x0: 16000, x1: 0, y0: 0, y1: 9600, swap: false)
    let c = Calibration.fromCorners(rawCorners(wzor))
    #expect(prawie(c, wzor))
    #expect(prawie(c!.map(rx: 14400, ry: 960), (0.1, 0.1)))
  }

  @Test func zlaLiczbaPunktowAlboBrakRozpietosci() {
    let raw = rawCorners(Calibration())
    #expect(Calibration.fromCorners(Array(raw.prefix(3))) == nil)
    #expect(Calibration.fromCorners(raw + [(1, 1)]) == nil)
    #expect(Calibration.fromCorners([]) == nil)
    #expect(Calibration.fromCorners(Array(repeating: (8000, 4000), count: 4)) == nil)
    #expect(Calibration.fromCorners([(1000, 1000), (1000, 1000), (1000, 9000), (1000, 9000)]) == nil)   // zero w poziomie
  }

  @Test func plikZRepoDekodujeSie() throws {
    let d = try #require(FileManager.default.contents(atPath: repoCalibrationFile))
    let c = try JSONDecoder().decode(Calibration.self, from: d)
    // Plik w repo to kalibracja domyślna paczki: poprawne zakresy osi w okolicy zakresu deskryptora HID (0…16383).
    #expect(c.x0 < c.x1 && c.y0 < c.y1)
    #expect([c.x0, c.x1, c.y0, c.y1].allSatisfy { $0 > -1000 && $0 < 17400 })
    #expect(Calibration.load(from: repoCalibrationFile) == c)
  }

  @Test func zapisIOdczytWKataloguTymczasowym() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MOCoreTests-cal-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("ekranik-kalibracja.json").path

    #expect(Calibration.load(from: path) == Calibration())              // brak pliku
    let c = Calibration(x0: 12.5, x1: 16000.25, y0: -3, y1: 9500, swap: true)
    #expect(c.save(to: path))
    #expect(Calibration.load(from: path) == c)
    // Format pliku: obiekt JSON z kluczami x0, x1, y0, y1, swap (jak config/ekranik-kalibracja.json).
    let zapisane = try #require(FileManager.default.contents(atPath: path))
    let o = try #require(try JSONSerialization.jsonObject(with: zapisane) as? [String: Any])
    #expect(Set(o.keys) == ["x0", "x1", "y0", "y1", "swap"])

    try Data("{\"x0\":1".utf8).write(to: URL(fileURLWithPath: path))     // uszkodzony JSON
    #expect(Calibration.load(from: path) == Calibration())
    try Data("{\"x0\":1,\"x1\":2,\"y0\":3,\"y1\":4}".utf8).write(to: URL(fileURLWithPath: path))   // brak klucza swap
    #expect(Calibration.load(from: path) == Calibration())
    #expect(!c.save(to: dir.appendingPathComponent("brak/kalibracja.json").path))   // katalog nie istnieje
  }

  @Test func trasaKalibracjiPunktToPrzylozeniePalca() {
    var z = CalibrationCollector()
    let a = z.report(isDown: true, rx: 1000, ry: 2000)
    let ruch = z.report(isDown: true, rx: 1500, ry: 2600)               // palec się przesuwa: punkt bez zmian
    let gora = z.report(isDown: false, rx: 1500, ry: 2600)
    #expect(a == .none)
    #expect(ruch == .none)
    #expect(gora == .point(count: 1, rx: 1000, ry: 2000))
    let samoOderwanie = z.report(isDown: false, rx: 5, ry: 5)          // oderwanie bez przyłożenia
    #expect(samoOderwanie == .none)
    #expect(z.points.count == 1)
    #expect(!z.finished)
  }

  @Test func trasaKalibracjiCzteryPunktyIKoniec() {
    let wzor = Calibration(x0: -40.5, x1: 16340.25, y0: 80.125, y1: 9690.75, swap: false)
    let raw = rawCorners(wzor)
    var z = CalibrationCollector()
    var kroki: [CalibrationCollector.Step] = []
    for p in raw {
      _ = z.report(isDown: true, rx: p.0, ry: p.1)
      kroki.append(z.report(isDown: false, rx: p.0, ry: p.1))
    }
    #expect(kroki[0] == .point(count: 1, rx: raw[0].0, ry: raw[0].1))
    #expect(kroki[1] == .point(count: 2, rx: raw[1].0, ry: raw[1].1))
    #expect(kroki[2] == .point(count: 3, rx: raw[2].0, ry: raw[2].1))
    guard case let .done(rx, ry, c) = kroki[3] else { Issue.record("brak .done po 4 punktach: \(kroki[3])"); return }
    #expect(rx == raw[3].0 && ry == raw[3].1)
    #expect(prawie(c, wzor))
    #expect(c == Calibration.fromCorners(raw))
    #expect(z.finished)
    // Po zakończeniu kolejne stuknięcia nic nie robią.
    let poKoncuDol = z.report(isDown: true, rx: 1, ry: 1)
    let poKoncuGora = z.report(isDown: false, rx: 1, ry: 1)
    #expect(poKoncuDol == .none && poKoncuGora == .none)
    #expect(z.points.count == 4)
  }

  @Test func trasaKalibracjiBezRozpietosciZaczynaOdNowa() {
    var z = CalibrationCollector()
    var ostatni = CalibrationCollector.Step.none
    for _ in 0..<4 {
      _ = z.report(isDown: true, rx: 8000, ry: 4000)
      ostatni = z.report(isDown: false, rx: 8000, ry: 4000)
    }
    #expect(ostatni == .rejected(rx: 8000, ry: 4000))
    #expect(z.points.isEmpty)
    #expect(!z.finished)
    // Druga próba z poprawnymi punktami kończy się kalibracją.
    for p in rawCorners(Calibration()) {
      _ = z.report(isDown: true, rx: p.0, ry: p.1)
      ostatni = z.report(isDown: false, rx: p.0, ry: p.1)
    }
    guard case let .done(_, _, c) = ostatni else { Issue.record("brak .done w drugiej próbie: \(ostatni)"); return }
    #expect(prawie(c, Calibration()))
  }
}
