// Transkrypcja w usłudze: ciało żądania niesie język nagrania (przełącznik w kapsule Glauki); bez języka — bez pola,
// a usługa bierze ustawienie globalne.
import Foundation
import Testing
@testable import MOCore

@Suite struct TranskrypcjaJezykTests {
  @Test func cialoTranskrypcjiNiesieJezykNagrania() throws {
    let adres = URL(string: "http://127.0.0.1:47970/api/commander/transcribe")!
    for j in ["en", "pl"] {
      let r = zadanieTranskrypcji(adres: adres, wavDane: Data([1, 2]), jezyk: j)
      let o = try #require(try JSONSerialization.jsonObject(with: r.httpBody!) as? [String: Any])
      #expect(o["language"] as? String == j, "klucze ciała: \(o.keys.sorted())")
    }
    for j in [nil, "de"] as [String?] {
      let r = zadanieTranskrypcji(adres: adres, wavDane: Data([1, 2]), jezyk: j)
      let o = try #require(try JSONSerialization.jsonObject(with: r.httpBody!) as? [String: Any])
      #expect(o.keys.sorted() == ["audio", "mimeType"], "bez języka: usługa bierze ustawienie globalne")
    }
  }

}
