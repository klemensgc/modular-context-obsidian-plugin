// Krok Obsidian w Hubie: wiersz „Obsidian vault” z przyciskiem „Choose…” ma znak stanu w kolumnie znaku jak sąsiednie
// wiersze tej listy (✓ przy wybranym vaulcie, „…” w trakcie odczytu, „·” bez wyboru).
import Foundation
import Testing
@testable import MOCore

private func vaultLine(_ s: HubScreen) -> HubLine? {
  HubLines.lines(HubLines.parts(s)).first { $0.label == HubCopy.obsidianVault }
}

@Suite struct HubObsidianZnakTests {
  @Test func wierszVaultuMaZnakJakSasiednie() throws {
    let chosen = try #require(vaultLine(OptionalSteps.obsidian(found: true, vault: "~/Vaults/Studio", on: true)))
    #expect(chosen.mark == .done, "wiersz z wybranym vaultem bez ✓: \(String(describing: chosen.mark))")
    #expect(chosen.value == "~/Vaults/Studio")
    let none = try #require(vaultLine(OptionalSteps.obsidian(found: true, vault: nil, on: false)))
    #expect(none.mark == .todo)
    let checking = try #require(vaultLine(OptionalSteps.obsidian(found: true, vault: nil, checking: true, on: false)))
    #expect(checking.mark == .progress)
    #expect(checking.help == HubCopy.obsidianVaultChecking, "w trakcie odczytu: \(checking.help)")
  }

  @Test func wierszBezZnakuZostajeBezZnaku() {
    let line = HubLines.lines(HubLines.parts(HubScreen(title: "t", blocks: [.items(header: nil, [
      HubItem("Row", button: HubButton("Go", .chooseObsidianVault)),
    ])]))).first { $0.label == "Row" }
    #expect(line != nil && line?.mark == nil)
  }
}
