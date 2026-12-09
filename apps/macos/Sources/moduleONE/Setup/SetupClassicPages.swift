// Strona „What modularOS may do” (tylko przy budowie ze źródeł; w gotowej aplikacji te same przełączniki stoją przy
// źródłach na stronie „Your vault”) i spis przycisków wszystkich stron okna dla danego stanu (testy twardej linii:
// każdy przycisk zmieniający Maca, na każdej stronie, bez fokusu klawiatury).
import MOCore
import SwiftUI

struct SetupClassicConsentsPage: View {
  let consents: SetupClassicConsents
  let perform: (SetupAction) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SetupClassicHeader(title: SetupCopy.Classic.consents, lead: [ClassicLine(SetupCopy.Classic.consentsLead, .muted)])
      SetupClassicConsentsView(consents: consents, perform: perform)
    }
  }
}

enum SetupClassicPages {
  /// Przyciski strony, którą okno pokazuje dla stanu `s` (tak jak `SetupClassicView`), razem z arkuszami.
  static func buttons(_ s: SetupViewState, readyApp: Bool) -> [SetupClassicButton] {
    if let v = s.vaultSheet { return SetupClassicVaultSheetModel.make(v).allButtons }
    switch SetupClassic.selected(s, readyApp: readyApp) {
    case .mac: return SetupClassicMacModel.allButtons(SetupClassicMacModel.make(s.mac))
    case .permissions: return SetupClassicDataModel.make(s.permissions).allButtons
    case .vault: return SetupClassicVaultModel.make(s, readyApp: readyApp).allButtons
    case .installed: return SetupClassicInstalledModel.make(s.installed).allButtons
    }
  }

  /// Przełączniki zgód strony pokazanej dla stanu `s`.
  static func toggles(_ s: SetupViewState, readyApp: Bool) -> [SetupClassicToggle] {
    guard s.vaultSheet == nil else { return [] }
    switch SetupClassic.selected(s, readyApp: readyApp) {
    case .permissions: return SetupClassicDataModel.make(s.permissions).allToggles
    case .vault: return SetupClassicVaultModel.make(s, readyApp: readyApp).consents?.allToggles ?? []
    default: return []
    }
  }
}
