// Teksty pola „+” przewodnika (krok 3 „Start your first agent” › „Set up with Claude”) i porażek przed jego startem.
// Krok 3 otwiera pole wprost, bez osobnego ekranu w oknie „Get started”; agent rusza wyłącznie po „Start” w polu.
// Zgoda na dawne prompty pada tylko w Learn („Allow and read”). Stałe czytają `GuideLaunch`, `PlusAgentDriver`
// i `HubController`.
import Foundation

public enum AgentGuideCopy {
  /// Pole „+” przy wcięciu jest zajęte: okno zostaje otwarte.
  public static let plusBusy = "The field at the notch is in use. Finish or cancel what's there, then click again."

  // pole „+” przewodnika
  public static let folderNew = "\(AgentGuideSkill.folderName) (new folder)"
  public static let folderExisting = AgentGuideSkill.folderName
  /// Zdanie pod polem: co zrobi „Start” i jedyny ekran, który Claude Code może pokazać przed pierwszą odpowiedzią.
  public static let fieldNote = "Opens Claude in a new Terminal window. If it asks to trust the folder, press Enter."
  public static let noteNew = fieldNote
  public static let noteExisting = fieldNote
  /// Folder ma własne ustawienia Claude Code: przewodnik nie rusza i niczego tam nie zapisuje.
  public static let foreignSettings = "The folder \(AgentGuideSkill.folderName) already has its own Claude settings. Rename or move that folder, then click Start again."

  // porażki przed uruchomieniem (prawdziwe zdanie pod polem; nic nie ruszyło)
  public static let noSkill = "This copy of modularOS is missing the guide. Nothing was started. Update modularOS, then try again."
  public static let badFolder = "The folder \(AgentGuideSkill.folderName) in your home folder can't be used. Rename it, then press Start again."
  public static let installFailed = "Couldn't prepare the folder \(AgentGuideSkill.folderName). Nothing was started. Press Start to try again."
  public static let addFailed = "Couldn't add the folder \(AgentGuideSkill.folderName) to modularOS. Nothing was started. Press Start to try again."
}
