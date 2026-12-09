// Czyściciel tekstu zgłoszenia w aplikacji (`TelemetryScrub`) daje bajt w bajt to samo co czyściciel usługi na wspólnym
// wektorze `core/packages/shared/telemetry/scrub-vector.json` (ten sam plik sprawdza usługa), a tekst już oczyszczony
// przechodzi przez niego bez zmian. Wejścia wektora są fragmentami sklejanymi bez separatora.
import Foundation
import Testing
@testable import MOCore

private let repo = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()

private struct ScrubVector: Decodable {
  struct Host: Decodable { let raw: String; let variants: [String] }
  struct Ctx: Decodable { let home: String; let userNames: [String]; let hostNames: [String]; let names: [String]?; let maxLength: Int }
  struct Case: Decodable { let input: [String]; let maxLength: Int?; let expected: String }
  let hostVariants: [Host]
  let context: Ctx
  let cases: [Case]

  static func load() throws -> ScrubVector {
    try JSONDecoder().decode(ScrubVector.self, from: Data(contentsOf: repo.appendingPathComponent("core/packages/shared/telemetry/scrub-vector.json")))
  }

  func ctx(_ max: Int?) -> TelemetryScrubContext {
    TelemetryScrubContext(homes: [context.home], userNames: context.userNames, hostNames: context.hostNames,
                          names: context.names ?? [], maxLength: max ?? context.maxLength)
  }
}

@Suite struct TelemetryScrubTests {
  @Test func hostVariantsMatchService() throws {
    let v = try ScrubVector.load()
    #expect(v.hostVariants.count >= 3)
    for h in v.hostVariants { #expect(TelemetryScrub.hostVariants(h.raw) == h.variants, "\(h.raw)") }
  }

  @Test func scrubMatchesServiceByteForByte() throws {
    let v = try ScrubVector.load()
    #expect(v.cases.count >= 25)
    for c in v.cases {
      let got = TelemetryScrub.scrub(c.input.joined(), v.ctx(c.maxLength))
      #expect(got == c.expected, "\(c.input.joined()) → \(got)")
    }
  }

  @Test func scrubbedTextIsStable() throws {
    let v = try ScrubVector.load()
    for c in v.cases { #expect(TelemetryScrub.scrub(c.expected, v.ctx(c.maxLength)) == c.expected, "\(c.expected)") }
  }

  @Test func maskedCountCountsNewTokensOnly() {
    #expect(TelemetryScrub.maskedCount(before: "a <path> b", after: "a <path> b [email] <host>") == 2)
    #expect(TelemetryScrub.maskedCount(before: "x", after: "x") == 0)
  }

  @Test func systemContextKnowsThisMac() {
    let s = TelemetryScrubContext.system
    #expect(s.homes.contains(NSHomeDirectory()))
    #expect(s.userNames.contains(NSUserName()))
    #expect(!s.hostNames.isEmpty)
  }
}
