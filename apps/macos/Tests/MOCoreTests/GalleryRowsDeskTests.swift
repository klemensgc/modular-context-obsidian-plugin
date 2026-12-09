// Lista okna Agent Gallery bez biurka superagenta: wiersze „your prompts”, „vault” i „sent” są domyślnie schowane,
// a ich ekrany i kod zostają (parametr `desk`).
import Foundation
import Testing
@testable import MOCore

@Suite struct GalleryRowsDeskTests {
  static let deskIds: Set<String> = ["s:prompts", "s:vault", "s:sent"]

  @Test func listaBezBiurkaDomyslnie() {
    let ids = Set(GalleryRows.list(GalleryModel(), work: nil, workAvailable: nil).map(\.id))
    #expect(ids.isDisjoint(with: Self.deskIds))
    #expect(ids.contains("s:work"))
    let withDesk = Set(GalleryRows.list(GalleryModel(), work: nil, workAvailable: nil, desk: true).map(\.id))
    #expect(Self.deskIds.isSubset(of: withDesk))
  }
}
