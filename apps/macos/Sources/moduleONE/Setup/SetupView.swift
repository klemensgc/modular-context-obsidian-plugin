// Korzeń okna „Repair modularOS” (zwykłe okno macOS z paskiem tytułu): widok w nowym wyglądzie
// (`SetupClassicView`) ze stanu kontrolera. Wszystko, co widać, składają czyste modele (`SetupClassicMacModel`,
// `SetupClassicDataModel`, `SetupClassicVaultModel`, `SetupClassicInstalledModel`); widok oddaje wyłącznie akcje
// przycisków (`SetupClassic.press`), przełączników (`SetupClassic.flip`) i paska bocznego.
import AppKit
import MOCore
import SwiftUI

struct SetupView: View {
  let state: SetupViewState
  let perform: (SetupAction) -> Void
  var detailsOpen = false

  var body: some View {
    SetupClassicView(state: state, perform: perform, detailsOpen: detailsOpen)
  }
}
